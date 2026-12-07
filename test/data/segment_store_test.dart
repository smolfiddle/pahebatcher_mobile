import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/storage/segment_store.dart';
import 'package:pahebatcher/data/storage/task_registry.dart';
import 'package:pahebatcher/domain/errors.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/download_task.dart';

void main() {
  late Directory root;
  late SegmentStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('segment_store');
    store = SegmentStore(root: root, taskId: 'task-1');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  Future<SegmentManifest> init([int total = 3]) {
    return store.initialize(
      totalSegments: total,
      episodeNumber: 12,
      episodeSessionId: 'ep-session',
      audio: AudioVariant.sub,
      qualityLabel: '1080p',
    );
  }

  test('initialize writes a spec-shaped manifest', () async {
    await init();

    final json = await store.manifestFile.readAsString();
    final reloaded = await store.readManifest();

    expect(json, contains('"episode"'));
    expect(json, contains('"number":12'));
    expect(json, contains('"sessionId":"ep-session"'));
    expect(json, contains('"quality":"1080p"'));
    expect(reloaded.totalSegments, 3);
    expect(reloaded.segments, isEmpty);
  });

  test(
    'writeSegment renames atomically and records plaintext checksum',
    () async {
      await init();
      final record = await store.writeSegment(0, [1, 2, 3, 4]);

      expect(await store.tempSegmentFile(0).exists(), isFalse);
      expect(await store.segmentFile(0).exists(), isTrue);
      expect(record.state, SegmentState.done);
      expect(record.bytes, 4);
      expect(record.sha256, hasLength(64));
    },
  );

  test(
    'missingOrCorrupt reports missing, failed and corrupt segments',
    () async {
      final manifest = await init(4);
      manifest.segments[0] = await store.writeSegment(0, [1, 2]);
      manifest.segments[1] = (await store.writeSegment(1, [
        3,
        4,
      ])).copyWith(state: SegmentState.failed);
      await store.segmentFile(1).writeAsBytes([7, 7]);
      manifest.segments[2] = await store.writeSegment(2, [5, 6]);

      expect(await store.missingOrCorrupt(manifest), [1, 3]);
    },
  );

  test('truncated segment is detected by checksum', () async {
    final manifest = await init(1);
    manifest.segments[0] = await store.writeSegment(0, [1, 2, 3, 4]);
    await store.segmentFile(0).writeAsBytes([1, 2]);

    expect(await store.missingOrCorrupt(manifest), [0]);
  });

  test(
    'readAllSegments concatenates in order or throws when missing',
    () async {
      await init(2);
      await store.writeSegment(0, [1, 2]);
      await store.writeSegment(1, [3]);

      expect(await store.readAllSegments(2), [1, 2, 3]);
      await expectLater(
        store.readAllSegments(3),
        throwsA(isA<StorageException>()),
      );
    },
  );

  test('deleteTask removes the whole task directory', () async {
    await init();
    await store.writeSegment(0, [1]);

    await store.deleteTask();
    expect(await store.taskDirectory.exists(), isFalse);
  });

  group('TaskRegistry', () {
    late TaskRegistry registry;

    setUp(() {
      registry = TaskRegistry(root: root);
    });

    DownloadTask task(TaskState state) {
      final now = DateTime.utc(2026, 10, 19);
      return DownloadTask(
        taskId: 't1',
        animeSessionId: 'anime-1',
        animeTitle: 'Naruto',
        episodeNumber: 1,
        episodeSessionId: 'ep-1',
        playUrl: Uri.parse('https://animepahe.pw/play/x/y'),
        audio: AudioVariant.sub,
        qualityLabel: '1080p',
        state: state,
        totalSegments: 10,
        completedSegments: 4,
        createdAt: now,
        updatedAt: now,
      );
    }

    test('round-trips tasks through atomic writes', () async {
      await registry.save([task(TaskState.downloading)]);

      final loaded = await registry.load();
      expect(loaded, hasLength(1));
      expect(loaded.single.state, TaskState.downloading);
      expect(loaded.single.completedSegments, 4);
      expect(loaded.single.playUrl.host, 'animepahe.pw');
    });

    test('persists the queue-wide pause flag', () async {
      await registry.save([task(TaskState.paused)], queuePaused: true);

      final state = await registry.loadState();
      expect(state.queuePaused, isTrue);
      expect(state.tasks.single.state, TaskState.paused);

      await registry.save(state.tasks, queuePaused: false);
      expect((await registry.loadState()).queuePaused, isFalse);
    });

    test('corrupt registry yields empty list instead of crashing', () async {
      await File('${root.path}/tasks.json').writeAsString('{oops');

      expect(await registry.load(), isEmpty);
    });
  });
}
