import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/storage/task_registry.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/download_task.dart';

DownloadTask goodTask() => DownloadTask(
  taskId: 'good-1',
  animeSessionId: 'anime-1',
  animeTitle: 'Naruto',
  episodeNumber: 1,
  episodeSessionId: 'ep-1',
  playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-1'),
  audio: AudioVariant.sub,
  qualityLabel: '1080p',
  state: TaskState.queued,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('task_registry');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('one wrong-typed row does not wipe the whole registry', () async {
    // Swarm C1-05: wrong-typed fields used to throw TypeError out of
    // tryParse and lose every task.
    final good = goodTask().toJson();
    final bad = Map<String, dynamic>.from(good)
      ..['taskId'] = 'bad-1'
      ..['episodeNumber'] = 'not-a-number'
      ..['totalSegments'] = <String>['x']
      ..['animeTitle'] = 42
      ..['playUrl'] = 7
      ..['qualityLabel'] = true;
    File('${root.path}/tasks.json').writeAsStringSync(
      jsonEncode({
        'schemaVersion': 2,
        'queuePaused': false,
        'tasks': [bad, good],
      }),
    );

    final state = await TaskRegistry(root: root).loadState();

    expect(state.tasks.map((t) => t.taskId), ['bad-1', 'good-1']);
    final badParsed = state.tasks.first;
    expect(badParsed.episodeNumber, 0);
    expect(badParsed.totalSegments, 0);
    expect(badParsed.animeTitle, '');
    expect(badParsed.qualityLabel, '1080p');
  });

  test('SegmentRecord.tryParse tolerates wrong-typed fields', () {
    final record = SegmentRecord.tryParse({
      'index': 3,
      'bytes': 'many',
      'sha256': 9,
      'state': 'done',
    });

    expect(record, isNotNull);
    expect(record!.index, 3);
    expect(record.bytes, 0);
    expect(record.sha256, '');
    expect(record.state, SegmentState.done);
  });
}
