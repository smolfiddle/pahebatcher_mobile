import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class SegmentRecordSpike {
  const SegmentRecordSpike({
    required this.index,
    required this.bytes,
    required this.sha256,
  });

  factory SegmentRecordSpike.fromJson(Map<String, dynamic> json) {
    return SegmentRecordSpike(
      index: json['index'] as int,
      bytes: json['bytes'] as int,
      sha256: json['sha256'] as String,
    );
  }

  final int index;
  final int bytes;
  final String sha256;

  Map<String, dynamic> toJson() => {
    'index': index,
    'bytes': bytes,
    'sha256': sha256,
  };
}

class SegmentManifestSpike {
  SegmentManifestSpike({required this.taskId, required this.totalSegments});

  factory SegmentManifestSpike.fromJson(Map<String, dynamic> json) {
    final segments = <int, SegmentRecordSpike>{};
    for (final raw in json['segments'] as List<dynamic>) {
      final record = SegmentRecordSpike.fromJson(
        (raw as Map).cast<String, dynamic>(),
      );
      segments[record.index] = record;
    }
    return SegmentManifestSpike(
      taskId: json['taskId'] as String,
      totalSegments: json['totalSegments'] as int,
    )..segments.addAll(segments);
  }

  final String taskId;
  final int totalSegments;
  final Map<int, SegmentRecordSpike> segments = {};

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'totalSegments': totalSegments,
    'segments': segments.values.map((record) => record.toJson()).toList(),
  };
}

class SegmentStoreSpike {
  SegmentStoreSpike({required Directory root, required this.taskId})
    : taskDirectory = Directory(p.join(root.path, taskId));

  final String taskId;
  final Directory taskDirectory;

  File get manifestFile => File(p.join(taskDirectory.path, 'manifest.json'));

  File segmentFile(int index) =>
      File(p.join(taskDirectory.path, 'seg_${_pad(index)}.ts'));

  File tempSegmentFile(int index) =>
      File(p.join(taskDirectory.path, 'seg_${_pad(index)}.ts.tmp'));

  Future<SegmentManifestSpike> initialize(int totalSegments) async {
    await taskDirectory.create(recursive: true);
    final manifest = SegmentManifestSpike(
      taskId: taskId,
      totalSegments: totalSegments,
    );
    await _writeManifest(manifest);
    return manifest;
  }

  Future<SegmentRecordSpike> writeSegment(int index, List<int> bytes) async {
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
    return SegmentRecordSpike(
      index: index,
      bytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
  }

  Future<SegmentManifestSpike> readManifest() async {
    if (!await manifestFile.exists()) {
      throw StateError('Manifest missing for task $taskId');
    }
    final json = jsonDecode(await manifestFile.readAsString());
    return SegmentManifestSpike.fromJson(json as Map<String, dynamic>);
  }

  Future<void> recordSegment(
    SegmentManifestSpike manifest,
    SegmentRecordSpike record,
  ) async {
    manifest.segments[record.index] = record;
    await _writeManifest(manifest);
  }

  Future<List<int>> missingOrCorrupt(SegmentManifestSpike manifest) async {
    final pending = <int>[];
    for (var index = 0; index < manifest.totalSegments; index++) {
      final record = manifest.segments[index];
      final file = segmentFile(index);
      if (record == null || !await file.exists()) {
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

  Future<void> _writeManifest(SegmentManifestSpike manifest) async {
    final temp = File('${manifestFile.path}.tmp');
    await temp.writeAsString(jsonEncode(manifest.toJson()), flush: true);
    await temp.rename(manifestFile.path);
  }

  static String _pad(int index) => index.toString().padLeft(6, '0');
}
