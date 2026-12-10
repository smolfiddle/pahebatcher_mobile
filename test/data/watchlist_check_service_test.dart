import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/download_repository.dart';
import 'package:pahebatcher/data/services/watchlist_check_service.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/download_task.dart';
import 'package:pahebatcher/domain/models/watchlist_entry.dart';

Anime anime([String session = 'a1']) => Anime(
  sessionId: session,
  title: 'Naruto',
  pageUrl: Uri.parse('https://animepahe.pw/anime/$session'),
);

AnimeRelease release(int number, {AudioVariant audio = AudioVariant.sub}) =>
    AnimeRelease(
      number: number,
      sessionId: 'ep-$number-${audio.label}',
      animeSessionId: 'a1',
      audio: audio,
      playUrl: Uri.parse('https://animepahe.pw/play/a1/ep-$number'),
    );

DownloadTask task(
  String id,
  int number, {
  TaskState state = TaskState.queued,
}) => DownloadTask(
  taskId: id,
  animeSessionId: 'a1',
  animeTitle: 'Naruto',
  episodeNumber: number,
  episodeSessionId: 'ep-$number',
  playUrl: Uri.parse('https://animepahe.pw/play/a1/ep-$number'),
  audio: AudioVariant.sub,
  qualityLabel: '1080p',
  state: state,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  late List<WatchlistEntry> stored;
  late List<DownloadTask> tasks;
  late StreamController<DownloadTask> taskStream;
  late List<AnimeRelease> enqueued;
  bool paused = false;
  int fetchCalls = 0;
  DateTime now = DateTime(2026);

  WatchlistCheckService buildService({
    List<AnimeRelease>? feed,
    AudioVariant? configured,
  }) => WatchlistCheckService(
    configuredAudio: configured == null ? null : () => configured,
    fetchAnime: (sessionId, {page = 1, titleHint}) async {
      fetchCalls++;
      if (fetchCalls > 1 && sessionId == 'a1') {
        throw Exception('404 dead entry');
      }
      return AnimeDetail(
        anime: anime(sessionId),
        releases: feed ?? [release(1), release(2)],
        currentPage: 1,
        lastPage: 1,
        totalEpisodes: 2,
      );
    },
    search: (_) async => [anime('a2')],
    tasks: () => tasks,
    queuePaused: () => paused,
    enqueueMany: (a, releases) async {
      enqueued.addAll(releases);
      final made = [
        for (final r in releases)
          task(
            't-${r.number}',
            r.number,
            state: paused ? TaskState.paused : TaskState.queued,
          ),
      ];
      tasks.addAll(made);
      return [
        for (final t in made)
          EnqueueOutcome(task: t, status: EnqueueStatus.queued),
      ];
    },
    watchTask: (id) => taskStream.stream.where((t) => t.taskId == id),
    loadWatchlist: () async => List.of(stored),
    saveWatchlist: (entries) async => stored = List.of(entries),
    clock: () => now,
    staleThreshold: const Duration(hours: 6),
  );

  setUp(() {
    stored = [
      WatchlistEntry(
        anime: anime(),
        addedAt: DateTime(2026),
        downloadedEpisodeNumbers: const {1},
      ),
    ];
    tasks = [];
    taskStream = StreamController<DownloadTask>.broadcast();
    enqueued = [];
    paused = false;
    fetchCalls = 0;
    now = DateTime(2026, 12, 1, 12);
  });

  tearDown(() => taskStream.close());

  test(
    'records history on completion for the normal (unpaused) path',
    () async {
      final service = buildService();
      final summary = await service.check(stored);

      expect(summary.newQueued, 1); // episode 2 only; 1 is in history
      expect(enqueued.map((r) => r.number), [2]);

      taskStream.add(task('t-2', 2, state: TaskState.completed));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(stored.single.downloadedEpisodeNumbers, {1, 2});
    },
  );

  test('backfills already-present episodes into history', () async {
    tasks = [task('done-2', 2, state: TaskState.completed)];
    final service = buildService();
    await service.check(stored);
    expect(stored.single.downloadedEpisodeNumbers, {1, 2});
    expect(enqueued, isEmpty);
  });

  test('does not update lastCheckedAt when a check fails', () async {
    stored = [
      WatchlistEntry(
        anime: anime(),
        addedAt: DateTime(2026),
        lastCheckedAt: DateTime(2026, 11, 1),
      ),
    ];
    // Force a failure on the first fetch for this dedicated service.
    final service = WatchlistCheckService(
      fetchAnime: (sessionId, {page = 1, titleHint}) =>
          throw Exception('challenge'),
      search: (_) async => [],
      tasks: () => [],
      queuePaused: () => false,
      enqueueMany: (a, releases) async => [],
      watchTask: (id) => const Stream.empty(),
      loadWatchlist: () async => List.of(stored),
      saveWatchlist: (entries) async => stored = List.of(entries),
      clock: () => now,
    );
    final summary = await service.check(stored);
    expect(summary.failed, 1);
    expect(stored.single.lastCheckedAt, DateTime(2026, 11, 1));
  });

  test('one failing entry does not abort the next', () async {
    stored = [
      WatchlistEntry(anime: anime('a1'), addedAt: DateTime(2026)),
      WatchlistEntry(anime: anime('a3'), addedAt: DateTime(2026)),
    ];
    var call = 0;
    final service = WatchlistCheckService(
      fetchAnime: (sessionId, {page = 1, titleHint}) async {
        call++;
        if (call == 1) throw Exception('boom');
        return AnimeDetail(
          anime: anime(sessionId),
          releases: [release(1)],
          currentPage: 1,
          lastPage: 1,
          totalEpisodes: 2,
        );
      },
      search: (_) async => [],
      tasks: () => [],
      queuePaused: () => false,
      enqueueMany: (a, releases) async => [],
      watchTask: (id) => const Stream.empty(),
      loadWatchlist: () async => List.of(stored),
      saveWatchlist: (entries) async => stored = List.of(entries),
      clock: () => now,
    );
    final summary = await service.check(stored);
    expect(summary.failed, 1);
    expect(call, 2);
  });

  test(
    'queues the configured DUB release when the episode offers it',
    () async {
      final service = buildService(
        configured: AudioVariant.dub,
        feed: [
          release(1),
          release(1, audio: AudioVariant.dub),
          release(2),
          release(2, audio: AudioVariant.dub),
        ],
      );
      final summary = await service.check(stored);

      expect(summary.newQueued, 1);
      expect(enqueued.single.number, 2);
      expect(enqueued.single.audio, AudioVariant.dub);
    },
  );

  test('falls back to SUB when the episode has no DUB release', () async {
    final service = buildService(configured: AudioVariant.dub);
    await service.check(stored);

    expect(enqueued.single.audio, AudioVariant.sub);
  });

  test('persisted entry audio is used without a live config', () async {
    stored = [
      WatchlistEntry(
        anime: anime(),
        addedAt: DateTime(2026),
        check: const WatchlistCheckSettings(audio: AudioVariant.dub),
        downloadedEpisodeNumbers: const {1},
      ),
    ];
    final service = buildService(
      feed: [
        release(1),
        release(2),
        release(2, audio: AudioVariant.dub),
      ],
    );
    await service.check(stored);

    expect(enqueued.single.audio, AudioVariant.dub);
  });

  test('auto-relinks a dead entry once and rescans (A4-03)', () async {
    var calls = 0;
    final service = WatchlistCheckService(
      fetchAnime: (sessionId, {page = 1, titleHint}) async {
        calls++;
        if (calls == 1) throw Exception('404 dead entry');
        return AnimeDetail(
          anime: anime(sessionId),
          releases: [release(1), release(2)],
          currentPage: 1,
          lastPage: 1,
          totalEpisodes: 2,
        );
      },
      search: (_) async => [anime('a2')],
      tasks: () => tasks,
      queuePaused: () => paused,
      enqueueMany: (a, releases) async {
        enqueued.addAll(releases);
        return [
          for (final r in releases)
            EnqueueOutcome(
              task: task('t-${r.number}', r.number),
              status: EnqueueStatus.queued,
            ),
        ];
      },
      watchTask: (id) => taskStream.stream.where((t) => t.taskId == id),
      loadWatchlist: () async => List.of(stored),
      saveWatchlist: (entries) async => stored = List.of(entries),
      clock: () => now,
    );

    final summary = await service.check(stored);

    expect(summary.newQueued, 1);
    expect(enqueued.map((r) => r.number), [2]);
    expect(stored.single.anime.sessionId, 'a2');
  });

  test('pending history reconciles against completed tasks (A4-15)', () async {
    stored = [
      WatchlistEntry(
        anime: anime(),
        addedAt: DateTime(2026),
        downloadedEpisodeNumbers: const {1},
        pendingEpisodeNumbers: const {2},
      ),
    ];
    tasks = [task('done-2', 2, state: TaskState.completed)];
    final service = buildService();

    await service.check(stored);

    // Episode 2 was completed while no listener was alive: the persisted
    // pending intent records it instead of re-downloading.
    expect(enqueued, isEmpty);
    expect(stored.single.downloadedEpisodeNumbers, {1, 2});
    expect(stored.single.pendingEpisodeNumbers, isEmpty);
  });

  test('resetHistory clears downloaded and pending numbers', () async {
    stored = [
      WatchlistEntry(
        anime: anime(),
        addedAt: DateTime(2026),
        downloadedEpisodeNumbers: const {1},
        pendingEpisodeNumbers: const {2},
      ),
    ];
    final service = buildService();
    await service.resetHistory(stored.single);
    expect(stored.single.downloadedEpisodeNumbers, isEmpty);
    expect(stored.single.pendingEpisodeNumbers, isEmpty);
  });
}
