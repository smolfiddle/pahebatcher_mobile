import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/app_config.dart';
import 'package:pahebatcher/domain/models/download_task.dart';
import 'package:pahebatcher/presentation/providers/download_providers.dart';
import 'package:pahebatcher/services/download_notification_service.dart';

DownloadTask task({
  required TaskState state,
  int totalSegments = 0,
  int completedSegments = 0,
}) {
  final now = DateTime.utc(2026, 10, 19);
  return DownloadTask(
    taskId: 't-${state.name}',
    animeSessionId: 'anime',
    animeTitle: 'Naruto',
    episodeNumber: 1,
    episodeSessionId: 'ep',
    playUrl: Uri.parse('https://animepahe.pw/play/anime/ep'),
    audio: AudioVariant.sub,
    qualityLabel: '1080p',
    state: state,
    totalSegments: totalSegments,
    completedSegments: completedSegments,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  test('describe aggregates active tasks', () {
    final text = DownloadNotificationService.describe([
      task(
        state: TaskState.downloading,
        totalSegments: 100,
        completedSegments: 40,
      ),
      task(state: TaskState.queued),
      task(
        state: TaskState.completed,
        totalSegments: 10,
        completedSegments: 10,
      ),
    ]);
    expect(text, '1 downloading \u00b7 1 queued \u00b7 40%');
  });

  test('describe reports idle when nothing is active', () {
    expect(
      DownloadNotificationService.describe([
        task(state: TaskState.completed),
        task(state: TaskState.cancelled),
      ]),
      'Idle',
    );
  });

  test('settingsFromConfig maps config fields', () {
    const config = AppConfig(
      quality: VideoQuality.p720,
      maxParallel: 3,
      hlsWorkers: 5,
      resolveAhead: 2,
      autoRetry: false,
      keepTemp: true,
    );
    final settings = settingsFromConfig(config);
    expect(settings.qualityLabel, '720p');
    expect(settings.maxParallel, 3);
    expect(settings.hlsWorkers, 5);
    expect(settings.resolveAhead, 2);
    expect(settings.autoRetry, isFalse);
    expect(settings.keepTemp, isTrue);
  });

  test('episodeDownloadKey is stable per rendition', () {
    expect(
      episodeDownloadKey('anime', 12, AudioVariant.dub),
      episodeDownloadKey('anime', 12, AudioVariant.dub),
    );
    expect(
      episodeDownloadKey('anime', 12, AudioVariant.dub),
      isNot(episodeDownloadKey('anime', 12, AudioVariant.sub)),
    );
  });
}
