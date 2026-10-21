import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/download_task.dart';
import 'package:pahebatcher/presentation/providers/download_providers.dart';
import 'package:pahebatcher/presentation/screens/downloads_screen.dart';

DownloadTask task({
  required String id,
  required String title,
  required int episode,
  required TaskState state,
  String session = 'anime-1',
  DateTime? updatedAt,
}) {
  final timestamp = updatedAt ?? DateTime(2026, 10, 20, 12, episode);
  return DownloadTask(
    taskId: id,
    animeSessionId: session,
    animeTitle: title,
    episodeNumber: episode,
    episodeSessionId: 'ep-$id',
    playUrl: Uri.parse('https://animepahe.pw/play/$session/ep-$id'),
    audio: AudioVariant.sub,
    qualityLabel: '1080p',
    state: state,
    totalSegments: 10,
    completedSegments: state == TaskState.completed ? 10 : 4,
    createdAt: timestamp,
    updatedAt: timestamp,
  );
}

void main() {
  testWidgets('downloads are grouped by series', (tester) async {
    final tasks = [
      task(
        id: '1',
        title: 'Tokyo Ghoul',
        episode: 1,
        state: TaskState.completed,
      ),
      task(
        id: '2',
        title: 'Tokyo Ghoul',
        episode: 2,
        state: TaskState.downloading,
      ),
      task(
        id: '3',
        title: 'Bleach',
        episode: 1,
        state: TaskState.queued,
        session: 'anime-2',
        updatedAt: DateTime(2026, 10, 20, 11),
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith((ref) => Stream.value(tasks)),
        ],
        child: const MaterialApp(home: DownloadsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('download-group-tokyo ghoul')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('download-group-bleach')), findsOneWidget);
    expect(
      find.text('2 downloads \u00b7 1 done \u00b7 1 active'),
      findsOneWidget,
    );
  });

  testWidgets('series row shows delete button', (tester) async {
    final tasks = [
      task(
        id: '1',
        title: 'Tokyo Ghoul',
        episode: 1,
        state: TaskState.completed,
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith((ref) => Stream.value(tasks)),
        ],
        child: const MaterialApp(home: DownloadsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('delete-series-tokyo ghoul')),
      findsOneWidget,
    );
  });
}
