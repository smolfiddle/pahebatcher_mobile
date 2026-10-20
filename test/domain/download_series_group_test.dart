import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/download_series_group.dart';
import 'package:pahebatcher/domain/models/download_task.dart';

DownloadTask task({
  required String id,
  required String title,
  required int episode,
  String session = 'anime-1',
  AudioVariant audio = AudioVariant.sub,
  TaskState state = TaskState.queued,
  String? posterUrl,
  DateTime? createdAt,
}) {
  final timestamp = createdAt ?? DateTime(2026, 10, 20, 12, episode);
  return DownloadTask(
    taskId: id,
    animeSessionId: session,
    animeTitle: title,
    posterUrl: posterUrl,
    episodeNumber: episode,
    episodeSessionId: 'ep-$id',
    playUrl: Uri.parse('https://animepahe.pw/play/$session/ep-$id'),
    audio: audio,
    qualityLabel: '1080p',
    state: state,
    createdAt: timestamp,
    updatedAt: timestamp,
  );
}

void main() {
  test('groups by normalized series title and sorts episodes', () {
    final groups = groupDownloadsBySeries([
      task(id: '3', title: 'Tokyo Ghoul', episode: 3, audio: AudioVariant.dub),
      task(id: '1', title: 'Tokyo Ghoul', episode: 1),
      task(id: '2', title: 'Tokyo Ghoul', episode: 2),
      task(id: '4', title: 'Bleach', episode: 1, session: 'anime-2'),
    ]);

    expect(groups, hasLength(2));
    expect(groups.first.title, 'Tokyo Ghoul');
    expect(groups.first.tasks.map((task) => task.episodeNumber), [1, 2, 3]);
    expect(groups.last.tasks.single.animeTitle, 'Bleach');
  });

  test('merges title variants and picks the first poster', () {
    final groups = groupDownloadsBySeries([
      task(
        id: '1',
        title: 'Tokyo Ghoul',
        episode: 1,
        session: 'old-session',
        posterUrl: 'https://animepahe.pw/poster.jpg',
      ),
      task(
        id: '2',
        title: ' tokyo  ghoul ',
        episode: 2,
        session: 'new-session',
      ),
    ]);

    expect(groups, hasLength(1));
    expect(groups.single.key, 'tokyo ghoul');
    expect(groups.single.posterUrl, 'https://animepahe.pw/poster.jpg');
    expect(groups.single.tasks, hasLength(2));
  });

  test('orders groups by the latest task creation', () {
    final groups = groupDownloadsBySeries([
      task(
        id: '1',
        title: 'Older',
        episode: 1,
        createdAt: DateTime(2026, 10, 20, 10),
      ),
      task(
        id: '2',
        title: 'Newer',
        episode: 1,
        createdAt: DateTime(2026, 10, 20, 12),
      ),
    ]);

    expect(groups.map((group) => group.title), ['Newer', 'Older']);
  });

  test('summarizes completed, active, paused and failed tasks', () {
    final group = groupDownloadsBySeries([
      task(id: '1', title: 'Show', episode: 1, state: TaskState.completed),
      task(id: '2', title: 'Show', episode: 2, state: TaskState.downloading),
      task(id: '3', title: 'Show', episode: 3, state: TaskState.paused),
      task(id: '4', title: 'Show', episode: 4, state: TaskState.failed),
      task(id: '5', title: 'Show', episode: 5, state: TaskState.queued),
    ]).single;

    expect(group.completedCount, 1);
    expect(group.activeCount, 2);
    expect(group.pausedCount, 1);
    expect(group.failedCount, 1);
  });
}
