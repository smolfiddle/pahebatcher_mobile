import 'dart:async';

import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/watchlist_entry.dart';
import '../../domain/title_key.dart';
import '../../domain/watchlist_check_planner.dart';
import '../repositories/download_repository.dart';

/// Outcome summary of one check run (port spec §6 step 9).
class WatchlistCheckSummary {
  const WatchlistCheckSummary({
    this.newQueued = 0,
    this.alreadyPresent = 0,
    this.deletedSkipped = 0,
    this.failed = 0,
    this.paused = false,
  });

  final int newQueued;
  final int alreadyPresent;
  final int deletedSkipped;
  final int failed;
  final bool paused;

  WatchlistCheckSummary operator +(WatchlistCheckSummary other) =>
      WatchlistCheckSummary(
        newQueued: newQueued + other.newQueued,
        alreadyPresent: alreadyPresent + other.alreadyPresent,
        deletedSkipped: deletedSkipped + other.deletedSkipped,
        failed: failed + other.failed,
        paused: paused || other.paused,
      );
}

/// Narrow capabilities the check needs. Keeping these as functions makes the
/// orchestration testable without mocking the entire repository interfaces.
typedef CheckFetchAnime = Future<AnimeDetail> Function(
  String sessionId, {
  int page,
  String? titleHint,
});
typedef CheckSearch = Future<List<Anime>> Function(String query);
typedef CheckEnqueue = Future<List<EnqueueOutcome>> Function(
  Anime anime,
  List<AnimeRelease> releases,
);
typedef CheckWatchTask = Stream<DownloadTask> Function(String taskId);
typedef CheckLoadWatchlist = Future<List<WatchlistEntry>> Function();
typedef CheckSaveWatchlist = Future<void> Function(List<WatchlistEntry> entries);

/// Foreground-only watchlist check (port spec D5). One failure must not abort
/// the run; queue pause is never released; history is written on completion.
class WatchlistCheckService {
  WatchlistCheckService({
    required this.fetchAnime,
    required this.search,
    required this.tasks,
    required this.queuePaused,
    required this.enqueueMany,
    required this.watchTask,
    required this.loadWatchlist,
    required this.saveWatchlist,
    DateTime Function()? clock,
    this.staleThreshold = const Duration(hours: 6),
  }) : _clock = clock ?? DateTime.now;

  final CheckFetchAnime fetchAnime;
  final CheckSearch search;
  final List<DownloadTask> Function() tasks;
  final bool Function() queuePaused;
  final CheckEnqueue enqueueMany;
  final CheckWatchTask watchTask;
  final CheckLoadWatchlist loadWatchlist;
  final CheckSaveWatchlist saveWatchlist;

  final DateTime Function() _clock;
  final Duration staleThreshold;

  bool _running = false;
  bool get isRunning => _running;

  /// Checks a set of entries sequentially and returns an aggregate summary.
  Future<WatchlistCheckSummary> check(
    List<WatchlistEntry> entries, {
    bool autoOnly = false,
  }) async {
    if (_running) return const WatchlistCheckSummary();
    _running = true;
    var summary = const WatchlistCheckSummary();
    try {
      for (final entry in entries) {
        if (autoOnly && !entry.check.autoDownload) continue;
        if (autoOnly &&
            entry.lastCheckedAt != null &&
            _clock().difference(entry.lastCheckedAt!) < staleThreshold) {
          continue;
        }
        try {
          summary = summary + await _checkOne(entry);
          // lastCheckedAt is updated only on success. A failure (e.g. a
          // Cloudflare challenge) must leave it unchanged (port §7).
          await _touch(entry);
        } catch (_) {
          summary = WatchlistCheckSummary(
            newQueued: summary.newQueued,
            alreadyPresent: summary.alreadyPresent,
            deletedSkipped: summary.deletedSkipped,
            failed: summary.failed + 1,
            paused: summary.paused,
          );
        }
      }
    } finally {
      _running = false;
    }
    return summary;
  }

  Future<WatchlistCheckSummary> _checkOne(WatchlistEntry entry) async {
    Anime target = entry.anime;
    final releases = <AnimeRelease>[];
    try {
      await _fetchAll(target, entry, releases);
    } catch (error) {
      if (!_isDeadEntry(error)) rethrow;
      // D12: one auto-relink attempt, then rescan or mark needs-attention.
      if (!await _autoRelink(entry)) rethrow;
      final current = await loadWatchlist();
      final linked = current
          .where((candidate) => candidate.matches(entry.anime))
          .cast<WatchlistEntry?>()
          .firstOrNull;
      if (linked == null) rethrow;
      target = linked.anime;
      releases.clear();
      await _fetchAll(target, entry, releases);
    }

    final byNumber = <int, AnimeRelease>{};
    for (final release in releases) {
      final current = byNumber[release.number];
      if (current == null || release.audio.index < current.audio.index) {
        byNumber[release.number] = release;
      }
    }
    final ordered = byNumber.values.toList()
      ..sort((a, b) => a.number.compareTo(b.number));

    final existing = <int>{};
    for (final task in tasks()) {
      if (task.state == TaskState.completed &&
          normalizeTitleKey(task.animeTitle) == entry.titleKey) {
        existing.add(task.episodeNumber);
      }
    }
    final plan = planWatchlistCheck(
      releases: ordered,
      downloadedNumbers: entry.downloadedEpisodeNumbers,
      existingNumbers: existing,
    );

    // Backfill history for files/tasks that already exist (port §6 step 4,
    // acceptance criterion 8). This is done synchronously so the next check
    // can skip them even if their task or public file is later deleted.
    if (plan.alreadyDownloaded.isNotEmpty) {
      await _addHistory(entry, plan.alreadyDownloaded);
    }

    if (plan.download.isNotEmpty) {
      final outcomes = await enqueueMany(
        target,
        plan.download,
      );
      for (final outcome in outcomes) {
        // Listen for every new task, paused or queued. Only the default
        // (unpaused) path used to be missed, which broke sticky deletion skip.
        if (outcome.status == EnqueueStatus.queued ||
            outcome.status == EnqueueStatus.reactivated ||
            outcome.task.state == TaskState.paused) {
          // Fire-and-forget: a check must not block on a multi-hour download.
          unawaited(_recordOnCompletion(entry, outcome.task.taskId));
        }
      }
    }
    return WatchlistCheckSummary(
      newQueued: plan.download.length,
      alreadyPresent: plan.alreadyDownloaded.length,
      deletedSkipped: plan.skippedDeleted.length,
      paused: queuePaused(),
    );
  }

  Future<void> _fetchAll(
    Anime target,
    WatchlistEntry entry,
    List<AnimeRelease> releases,
  ) async {
    var page = 1;
    while (true) {
      final detail = await fetchAnime(
        target.sessionId,
        page: page,
        titleHint: entry.anime.title,
      );
      releases.addAll(detail.releases);
      if (!detail.hasMorePages) break;
      page++;
      if (page > 50) break; // defensive bound against broken pagination
    }
  }

  /// One auto-relink attempt by normalized title (port D12). Mirrors the
  /// manual relink path without depending on the Riverpod controller.
  Future<bool> _autoRelink(WatchlistEntry entry) async {
    final title = entry.anime.title.trim();
    if (title.isEmpty || title == entry.anime.sessionId) return false;
    final results = await search(title);
    final normalized = normalizeTitleKey(title);
    final candidates = results
        .where(
          (result) =>
              result.sessionId != entry.anime.sessionId &&
              normalizeTitleKey(result.title) == normalized,
        )
        .toList();
    if (candidates.length != 1) return false;
    final current = await loadWatchlist();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(anime: candidates.first);
    }).toList();
    await saveWatchlist(updated);
    return true;
  }

  static bool _isDeadEntry(Object error) {
    if (error is AppException) {
      final text = error.message.toLowerCase();
      return text.contains('404') ||
          text.contains('not found') ||
          text.contains('dead') ||
          text.contains('removed');
    }
    return false;
  }

  /// Adds an episode number to history when its task completes (D11).
  Future<void> _recordOnCompletion(WatchlistEntry entry, String taskId) async {
    late final DownloadTask completed;
    try {
      completed = await watchTask(taskId)
          .firstWhere(
            (task) =>
                task.state == TaskState.completed ||
                task.state == TaskState.failed ||
                task.state == TaskState.cancelled,
          )
          .timeout(const Duration(hours: 4));
    } catch (_) {
      return;
    }
    if (completed.state != TaskState.completed) return;
    await _addHistory(entry, {completed.episodeNumber});
  }

  Future<void> _addHistory(WatchlistEntry entry, Iterable<int> numbers) async {
    final current = await loadWatchlist();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(
        downloadedEpisodeNumbers: {
          ...candidate.downloadedEpisodeNumbers,
          ...numbers,
        },
      );
    }).toList();
    await saveWatchlist(updated);
  }

  Future<void> _touch(WatchlistEntry entry) async {
    final current = await loadWatchlist();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(lastCheckedAt: _clock());
    }).toList();
    await saveWatchlist(updated);
  }

  /// Clears history for one entry (Reset history).
  Future<void> resetHistory(WatchlistEntry entry) async {
    final current = await loadWatchlist();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(downloadedEpisodeNumbers: const <int>{});
    }).toList();
    await saveWatchlist(updated);
  }
}
