import 'dart:async';

import '../../domain/models/anime.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/watchlist_entry.dart';
import '../../domain/title_key.dart';
import '../../domain/watchlist_check_planner.dart';
import '../repositories/animepahe_repository.dart';
import '../repositories/download_repository.dart';
import '../repositories/watchlist_repository.dart';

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

/// Foreground-only watchlist check (port spec D5). One failure must not abort
/// the run; queue pause is never released; history is written on completion.
class WatchlistCheckService {
  WatchlistCheckService({
    required this.animePahe,
    required this.downloads,
    required this.watchlist,
    DateTime Function()? clock,
    this.staleThreshold = const Duration(hours: 6),
  }) : _clock = clock ?? DateTime.now;

  final AnimePaheRepository animePahe;
  final DownloadRepository downloads;
  final WatchlistRepository watchlist;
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
        } catch (_) {
          summary = WatchlistCheckSummary(
            newQueued: summary.newQueued,
            alreadyPresent: summary.alreadyPresent,
            deletedSkipped: summary.deletedSkipped,
            failed: summary.failed + 1,
            paused: summary.paused,
          );
        }
        // Persist lastCheckedAt after every entry, success or failure (§6.8).
        await _touch(entry);
      }
    } finally {
      _running = false;
    }
    return summary;
  }

  Future<WatchlistCheckSummary> _checkOne(WatchlistEntry entry) async {
    // Fetch all release pages fresh, then keep one release per episode for
    // the configured audio (audio-variant sessions are merged by number).
    final releases = <AnimeRelease>[];
    var page = 1;
    while (true) {
      final detail = await animePahe.fetchAnime(
        entry.anime.sessionId,
        page: page,
        titleHint: entry.anime.title,
      );
      releases.addAll(detail.releases);
      if (!detail.hasMorePages) break;
      page++;
      if (page > 50) break; // defensive bound against a broken pagination loop
    }
    final byNumber = <int, AnimeRelease>{};
    for (final release in releases) {
      final current = byNumber[release.number];
      if (current == null || release.audio.index < current.audio.index) {
        byNumber[release.number] = release;
      }
    }
    final ordered = byNumber.values.toList()..sort((a, b) => a.number.compareTo(b.number));

    final existing = <int>{};
    for (final task in downloads.tasks) {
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

    final futures = <Future<void>>[];
    if (plan.download.isNotEmpty) {
      final outcomes = await downloads.enqueueMany(
        entry.anime,
        plan.download,
      );
      for (final outcome in outcomes) {
        if (outcome.task.state == TaskState.paused) {
          futures.add(_recordOnCompletion(entry, outcome.task.taskId));
        }
      }
    }
    await Future.wait(futures);
    return WatchlistCheckSummary(
      newQueued: plan.download.length,
      alreadyPresent: plan.alreadyDownloaded.length,
      deletedSkipped: plan.skippedDeleted.length,
      paused: downloads.queuePaused,
    );
  }

  /// Adds an episode number to history when its task completes (D11).
  Future<void> _recordOnCompletion(WatchlistEntry entry, String taskId) async {
    late final DownloadTask completed;
    try {
      completed = await downloads
          .watchTask(taskId)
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
    final current = await watchlist.load();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(
        downloadedEpisodeNumbers: {
          ...candidate.downloadedEpisodeNumbers,
          completed.episodeNumber,
        },
      );
    }).toList();
    await watchlist.save(updated);
  }

  Future<void> _touch(WatchlistEntry entry) async {
    final current = await watchlist.load();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(lastCheckedAt: _clock());
    }).toList();
    await watchlist.save(updated);
  }

  /// Clears history for one entry (Reset history).
  Future<void> resetHistory(WatchlistEntry entry) async {
    final current = await watchlist.load();
    final updated = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(downloadedEpisodeNumbers: const <int>{});
    }).toList();
    await watchlist.save(updated);
  }
}
