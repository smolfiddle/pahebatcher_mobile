import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/spikes/segment_store_spike.dart';

void main() {
  late Directory root;
  late SegmentStoreSpike store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('segment_store_spike');
    store = SegmentStoreSpike(root: root, taskId: 'task-1');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('writes segments atomically and records checksums', () async {
    final manifest = await store.initialize(3);
    final record = await store.writeSegment(0, [1, 2, 3, 4]);

    await store.recordSegment(manifest, record);

    expect(await store.tempSegmentFile(0).exists(), isFalse);
    expect(await store.segmentFile(0).exists(), isTrue);
    expect(record.sha256, hasLength(64));

    final reloaded = await store.readManifest();
    expect(reloaded.totalSegments, 3);
    expect(reloaded.segments[0]?.bytes, 4);
    expect(reloaded.segments[0]?.sha256, record.sha256);
  });

  test('resume plan lists only missing segments', () async {
    final manifest = await store.initialize(3);
    await store.recordSegment(manifest, await store.writeSegment(0, [1, 2]));
    await store.recordSegment(manifest, await store.writeSegment(1, [3, 4]));

    expect(await store.missingOrCorrupt(manifest), [2]);
  });

  test('resume plan re-downloads corrupt segments', () async {
    final manifest = await store.initialize(2);
    await store.recordSegment(manifest, await store.writeSegment(0, [1, 2]));
    await store.recordSegment(manifest, await store.writeSegment(1, [3, 4]));
    await store.segmentFile(1).writeAsBytes([9, 9]);

    expect(await store.missingOrCorrupt(manifest), [1]);
  });

  test('partial temp file is ignored on resume', () async {
    final manifest = await store.initialize(2);
    await store.recordSegment(manifest, await store.writeSegment(0, [1, 2]));
    await store.tempSegmentFile(1).writeAsBytes([5]);

    expect(await store.missingOrCorrupt(manifest), [1]);
  });
}
