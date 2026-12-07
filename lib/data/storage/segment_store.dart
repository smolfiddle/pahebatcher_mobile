import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/errors.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/download_task.dart';
import 'atomic_write.dart';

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
    this.playlistHash,
    Map<int, SegmentRecord>? segments,
  }) : segments = segments ?? {};

  factory SegmentManifest.fromJson(Map<String, dynamic> json) {
    final episode = (json['episode'] as Map?)?.cast<String, dynamic>() ?? {};
    final segments = <int, SegmentRecord>{};
    for (final raw in (json['segments'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final record = SegmentRecord.tryParse(raw.cast<String, dynamic>());
      if (record != null) segments[record.index] = record;
    }
    return SegmentManifest(
      taskId: json['taskId'] as String? ?? '',
      episodeNumber: (episode['number'] as num?)?.toInt() ?? 0,
      episodeSessionId: episode['sessionId'] as String? ?? '',
      audio: AudioVariant.values.firstWhere(
        (value) => value.name == json['audio'],
        orElse: () => AudioVariant.sub,
      ),
      qualityLabel: json['quality'] as String? ?? '1080p',
      totalSegments: (json['totalSegments'] as num?)?.toInt() ?? 0,
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      playlistHash: json['playlistHash'] is String
          ? json['playlistHash'] as String
          : null,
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

  /// Fingerprint of the media playlist these segments came from (INV-S10).
  /// Null for manifests written before playlist tracking existed.
  final String? playlistHash;

  final Map<int, SegmentRecord> segments;

  int get completedSegments =>
      segments.values.where((s) => s.state == SegmentState.done).length;

  int get failedSegments =>
      segments.values.where((s) => s.state == SegmentState.failed).length;

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'episode': {'number': episodeNumber, 'sessionId': episodeSessionId},
    'audio': audio.name,
    'quality': qualityLabel,
    'totalSegments': totalSegments,
    'playlistHash': playlistHash,
    'segments': segments.values.map((record) => record.toJson()).toList(),
    'updatedAt': updatedAt.toIso8601String(),
  };
}

/// Atomic, checksum-verified segment store (FR-6.x, spec 8.2).
///
/// Segments are written decrypted; the recorded SHA-256 is of the plaintext
/// segment so a corrupt or truncated file is detected on resume.
///
/// Manifest writes are serialized per store instance so concurrent segment
/// workers can never lose a record (INV-S9, defect D-07). The manifest map is
/// snapshotted synchronously before the first await.
///
/// [deleteTask] fences the store: it stops accepting new writes, waits for
/// in-flight ones, then removes the directory. A stale run can never resurrect
/// a deleted task directory (audit N2).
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

  Future<void> _manifestChain = Future<void>.value();
  final List<Future<void>> _inFlight = [];
  bool _closed = false;

  /// Test seam: awaited after the manifest temp file is written and before the
  /// rename (handoff appendix A.7).
  Future<void> Function()? debugBeforeRename;

  bool get isClosed => _closed;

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
    String? playlistHash,
  }) async {
    await taskDirectory.create(recursive: true);
    final manifest = SegmentManifest(
      taskId: taskId,
      episodeNumber: episodeNumber,
      episodeSessionId: episodeSessionId,
      audio: audio,
      qualityLabel: qualityLabel,
      totalSegments: totalSegments,
      playlistHash: playlistHash,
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
      throw StorageException(
        'Manifest is not valid JSON for $taskId',
        cause: error,
      );
    } on TypeError catch (error) {
      throw StorageException(
        'Manifest has wrong shape for $taskId',
        cause: error,
      );
    }
  }

  /// Serializes manifest writes through one chain. The manifest map is
  /// snapshotted synchronously (INV-S9) so a later write can never carry an
  /// older map than one already queued.
  Future<void> writeManifest(SegmentManifest manifest) {
    final payload = jsonEncode(manifest.toJson());
    final run = _manifestChain.then((_) => _writeManifestBytes(payload));
    _manifestChain = run.then<void>((_) {}, onError: (Object _) {});
    return _track(run);
  }

  Future<void> _writeManifestBytes(String payload) async {
    await _ensureOpen();
    await atomicWrite(
      manifestFile,
      payload,
      beforeRename: () async {
        // Fence re-check between the temp write and the rename (audit N2).
        await _ensureOpen();
        await debugBeforeRename?.call();
      },
    );
  }

  /// Writes the segment to `seg_XXXXXX.ts.tmp`, flushes, then atomically
  /// renames to `seg_XXXXXX.ts` (INV-3).
  Future<SegmentRecord> writeSegment(int index, List<int> bytes) {
    return _track(_writeSegment(index, bytes));
  }

  Future<SegmentRecord> _writeSegment(int index, List<int> bytes) async {
    await _ensureOpen();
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
    await _ensureOpen();
    await temp.rename(target.path);
    return SegmentRecord(
      index: index,
      bytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      state: SegmentState.done,
    );
  }

  /// Indices whose file is absent, is not recorded as done, or fails the
  /// recorded checksum (FR-6.3, FR-6.4). Expensive: reads and hashes every
  /// recorded segment — resume-entry only.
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

  /// Indices that are not durably complete: no done record or no file.
  /// Checksum-free (P6.5 PERF-03/ARCH-12): the write path already hashed the
  /// exact bytes it renamed, so the end-of-run gate needs completeness only.
  Future<List<int>> incompleteIndices(SegmentManifest manifest) async {
    final pending = <int>[];
    for (var index = 0; index < manifest.totalSegments; index++) {
      final record = manifest.segments[index];
      if (record == null || record.state != SegmentState.done) {
        pending.add(index);
        continue;
      }
      if (!await segmentFile(index).exists()) {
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

  /// Segment files in index order, for file-based remux (swarm C1-06) so
  /// assembly never materializes the whole episode on the main isolate.
  List<File> segmentFiles(int totalSegments) =>
      List.generate(totalSegments, segmentFile);

  /// Concatenated decrypted bytes in index order. Throws if any file is
  /// missing.
  Future<Uint8List> readAllSegments(int totalSegments) async {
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

  /// Removes every artifact of the task. Fences the store first: in-flight
  /// writes finish, new writes fail fast, and the directory cannot be
  /// recreated afterwards (audit N2).
  Future<void> deleteTask() async {
    _closed = true;
    await Future.wait(List<Future<void>>.of(_inFlight));
    await _manifestChain;
    if (await taskDirectory.exists()) {
      await taskDirectory.delete(recursive: true);
    }
  }

  /// Drops all segment files and the manifest so a drifted playlist can start
  /// clean (INV-S10, defect D-09). Keeps the store usable.
  Future<void> reset() async {
    await Future.wait(List<Future<void>>.of(_inFlight));
    await _manifestChain;
    if (await taskDirectory.exists()) {
      await taskDirectory.delete(recursive: true);
    }
    await taskDirectory.create(recursive: true);
  }

  Future<T> _track<T>(Future<T> action) async {
    final gate = Completer<void>();
    _inFlight.add(gate.future);
    try {
      return await action;
    } finally {
      gate.complete();
      _inFlight.remove(gate.future);
    }
  }

  Future<void> _ensureOpen() async {
    if (_closed) {
      throw StorageException('Segment store for $taskId is closed');
    }
  }

  static String _pad(int index) => index.toString().padLeft(6, '0');
}
