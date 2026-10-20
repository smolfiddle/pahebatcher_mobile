import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/errors.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/download_task.dart';

/// Per-task segment manifest (spec 8.2 manifest schema).
class SegmentManifest {
  SegmentManifest({
    required this.taskId,
    required this.episodeNumber,
    required this.episodeSessionId,
    required this.audio,
    required this.qualityLabel,
    required this.totalSegments,
    required this.updatedAt,
    Map<int, SegmentRecord>? segments,
  }) : segments = segments ?? {};

  factory SegmentManifest.fromJson(Map<String, dynamic> json) {
    final episode = (json['episode'] as Map?)?.cast<String, dynamic>() ?? {};
    final segments = <int, SegmentRecord>{};
    for (final raw in (json['segments'] as List? ?? const [])) {
      final record = SegmentRecord.fromJson(
        (raw as Map).cast<String, dynamic>(),
      );
      segments[record.index] = record;
    }
    return SegmentManifest(
      taskId: json['taskId'] as String,
      episodeNumber: (episode['number'] as num?)?.toInt() ?? 0,
      episodeSessionId: episode['sessionId'] as String? ?? '',
      audio: AudioVariant.values.firstWhere(
        (value) => value.name == json['audio'],
        orElse: () => AudioVariant.sub,
      ),
      qualityLabel: json['quality'] as String? ?? '1080p',
      totalSegments: (json['totalSegments'] as num?)?.toInt() ?? 0,
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      segments: segments,
    );
  }

  final String taskId;
  final int episodeNumber;
  final String episodeSessionId;
  final AudioVariant audio;
  final String qualityLabel;
  final int totalSegments;
  final DateTime updatedAt;
  final Map<int, SegmentRecord> segments;

  int get completedSegments =>
      segments.values.where((s) => s.state == SegmentState.done).length;

  int get failedSegments =>
      segments.values.where((s) => s.state == SegmentState.failed).length;

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'episode': {
      'number': episodeNumber,
      'sessionId': episodeSessionId,
    },
    'audio': audio.name,
    'quality': qualityLabel,
    'totalSegments': totalSegments,
    'segments': segments.values.map((record) => record.toJson()).toList(),
    'updatedAt': updatedAt.toIso8601String(),
  };
}

/// Atomic, checksum-verified segment store (FR-6.x, spec 8.2).
///
/// Segments are written decrypted; the recorded SHA-256 is of the plaintext
/// segment so a corrupt or truncated file is detected on resume.
class SegmentStore {
  SegmentStore({
    required Directory root,
    required this.taskId,
    DateTime Function()? clock,
  }) : taskDirectory = Directory(p.join(root.path, taskId)),
       _clock = clock ?? DateTime.now;

  final String taskId;
  final Directory taskDirectory;
  final DateTime Function() _clock;

  File get manifestFile => File(p.join(taskDirectory.path, 'manifest.json'));

  File segmentFile(int index) =>
      File(p.join(taskDirectory.path, 'seg_${_pad(index)}.ts'));

  File tempSegmentFile(int index) =>
      File(p.join(taskDirectory.path, 'seg_${_pad(index)}.ts.tmp'));

  Future<SegmentManifest> initialize({
    required int totalSegments,
    required int episodeNumber,
    required String episodeSessionId,
    required AudioVariant audio,
    required String qualityLabel,
  }) async {
    await taskDirectory.create(recursive: true);
    final manifest = SegmentManifest(
      taskId: taskId,
      episodeNumber: episodeNumber,
      episodeSessionId: episodeSessionId,
      audio: audio,
      qualityLabel: qualityLabel,
      totalSegments: totalSegments,
      updatedAt: _clock(),
    );
    await writeManifest(manifest);
    return manifest;
  }

  Future<SegmentManifest> readManifest() async {
    if (!await manifestFile.exists()) {
      throw StorageException('Manifest missing for task $taskId');
    }
    try {
      final json =
          jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
      return SegmentManifest.fromJson(json);
    } on FormatException catch (error) {
      throw StorageException('Manifest is not valid JSON for $taskId',
          cause: error);
    } on TypeError catch (error) {
      throw StorageException('Manifest has wrong shape for $taskId',
          cause: error);
    }
  }

  Future<void> writeManifest(SegmentManifest manifest) async {
    await taskDirectory.create(recursive: true);
    // Unique temp name: several segment workers persist the manifest
    // concurrently, and a shared temp path loses the rename race.
    final temp = File(
      '${manifestFile.path}.${_tempToken()}.tmp',
    );
    await temp.writeAsString(jsonEncode(manifest.toJson()), flush: true);
    await temp.rename(manifestFile.path);
  }

  static String _tempToken() {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final salt = Random().nextInt(1 << 32).toRadixString(16);
    return '$stamp-$salt';
  }

  /// Writes the segment to `seg_XXXXXX.ts.tmp`, flushes, then atomically
  /// renames to `seg_XXXXXX.ts` (INV-3).
  Future<SegmentRecord> writeSegment(int index, List<int> bytes) async {
    await taskDirectory.create(recursive: true);
    final target = segmentFile(index);
    final temp = tempSegmentFile(index);
    final handle = await temp.open(mode: FileMode.write);
    try {
      await handle.writeFrom(bytes);
      await handle.flush();
    } finally {
      await handle.close();
    }
    await temp.rename(target.path);
    return SegmentRecord(
      index: index,
      bytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      state: SegmentState.done,
    );
  }

  /// Indices whose file is absent, is not recorded as done, or fails the
  /// recorded checksum (FR-6.3, FR-6.4).
  Future<List<int>> missingOrCorrupt(SegmentManifest manifest) async {
    final pending = <int>[];
    for (var index = 0; index < manifest.totalSegments; index++) {
      final record = manifest.segments[index];
      final file = segmentFile(index);
      if (record == null ||
          record.state != SegmentState.done ||
          !await file.exists()) {
        pending.add(index);
        continue;
      }
      final digest = sha256.convert(await file.readAsBytes()).toString();
      if (digest != record.sha256) {
        pending.add(index);
      }
    }
    return pending;
  }

  Future<void> removeSegment(int index) async {
    final file = segmentFile(index);
    if (await file.exists()) {
      await file.delete();
    }
    final temp = tempSegmentFile(index);
    if (await temp.exists()) {
      await temp.delete();
    }
  }

  /// Concatenated decrypted bytes in index order. Throws if any file is
  /// missing.
  Future<List<int>> readAllSegments(int totalSegments) async {
    final builder = BytesBuilder(copy: false);
    for (var index = 0; index < totalSegments; index++) {
      final file = segmentFile(index);
      if (!await file.exists()) {
        throw StorageException('Segment $index missing in $taskId');
      }
      builder.add(await file.readAsBytes());
    }
    return builder.takeBytes();
  }

  Future<void> deleteTask() async {
    if (await taskDirectory.exists()) {
      await taskDirectory.delete(recursive: true);
    }
  }

  static String _pad(int index) => index.toString().padLeft(6, '0');
}
