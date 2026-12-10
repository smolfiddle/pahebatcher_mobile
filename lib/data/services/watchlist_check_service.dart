import 'dart:async';

import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/watchlist_entry.dart';
import '../../domain/title_key.dart';
import '../../domain/watchlist_check_planner.dart';
import '../../domain/watchlist_relink.dart';
import '../repositories/download_repository.dart';

/// Outcome summary of one check run (port spec §6 step 9).
class WatchlistCheckSummary {
  const WatchlistCheckSummary({
    this.newQueued = 0,
    this.alreadyPresent = 0,
    this.deletedSkipped = 0,
    this.failed = 0,
    this.paused = false,
    this.firstError,
  });

  final int newQueued;
  final int alreadyPresent;
  final int deletedSkipped;
  final int failed;
  final bool paused;

  /// First failure cause, so the UI can surface WHY a check failed instead
  /// of a bare count (swarm A4-13, spec NFR-2.2).
  final String? firstError;

  WatchlistCheckSummary operator +(WatchlistCheckSummary other) =>
      WatchlistCheckSummary(
        newQueued: newQueued + other.newQueued,
        alreadyPresent: alreadyPresent + other.alreadyPresent,
        deletedSkipped: deletedSkipped + other.deletedSkipped,
        failed: failed + other.failed,
        paused: paused || other.paused,
        firstError: firstError ?? other.firstError,
      );
}

/// Narrow capabilities the check needs. Keeping these as functions makes the
/// orchestration testable without mocking the entire repository interfaces.
typedef CheckFetchAnime =
    Future<AnimeDetail> Function(
      String sessionId, {
      int page,
      String? titleHint,
    });
typedef CheckSearch = Future<List<Anime>> Function(String query);
typedef CheckEnqueue =
    Future<List<EnqueueOutcome>> Function(
      Anime anime,
      List<AnimeRelease> releases,
    );
typedef CheckWatchTask = Stream<DownloadTask> Function(String taskId);
typedef CheckLoadWatchlist = Future<List<WatchlistEntry>> Function();
typedef CheckSaveWatchlist =
    Future<void> Function(List<WatchlistEntry> entries);

/// Serialized load→transform→save transaction (swarm A4-01). When wired
/// (production), this is `WatchlistRepository.update`, so check-service
/// mutations serialize against controller toggles on the same chain.
typedef CheckMutateWatchlist =
    Future<void> Function(
      List<WatchlistEntry> Function(List<WatchlistEntry> current) transform,
    );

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
    this.mutateWatchlist,
    this.configuredAudio,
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
  final CheckMutateWatchlist? mutateWatchlist;

  /// Fallback mutation chain for direct/test construction without a wired
  /// [mutateWatchlist]: serializes this service's own load→save pairs.
  Future<void> _mutationChain = Future<void>.value();

  /// One serialized watchlist mutation (swarm A4-01).
  Future<void> _mutate(
    List<WatchlistEntry> Function(List<WatchlistEntry> current) transform,
  ) {
    final mutate = mutateWatchlist;
    if (mutate != null) return mutate(transform);
    final run = _mutationChain.then((_) async {
      final current = await loadWatchlist();
      await saveWatchlist(transform(current));
    });
    _mutationChain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// Live AppConfig audio, inherited in V1 per spec 6.8 amendment
  /// (2026-12-01). Null in tests/direct use: the persisted per-entry
  /// setting is the fallback. Previously neither was consulted and the
  /// check always queued the lowest-index (SUB) release, so a profile
  /// configured for DUB still downloaded SUB (2026-12-07).
  final AudioVariant? Function()? configuredAudio;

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
        } catch (error) {
          summary = WatchlistCheckSummary(
            newQueued: summary.newQueued,
            alreadyPresent: summary.alreadyPresent,
            deletedSkipped: summary.deletedSkipped,
            failed: summary.failed + 1,
            paused: summary.paused,
            firstError:
                summary.firstError ??
                (error is AppException ? error.message : error.toString()),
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
      // The relinked entry now carries the NEW session ID, so session
      // matching against the old entry fails by design (A4-05); find it by
      // the title key _autoRelink just matched on.
      final linked = current
          .where(
            (candidate) =>
                candidate.matches(entry.anime) ||
                normalizeTitleKey(candidate.anime.title) == entry.titleKey,
          )
          .cast<WatchlistEntry?>()
          .firstOrNull;
      if (linked == null) rethrow;
      target = linked.anime;
      releases.clear();
      await _fetchAll(target, entry, releases);
    }

    // Reconcile persisted pending-history intent from earlier checks
    // (swarm A4-15) before planning, and fold any newly recorded episodes
    // into this plan's downloaded set.
    final reconciled = await _reconcilePending(entry);

    // One release per episode at the inherited audio when the episode
    // offers it; otherwise the lowest-index release (previous behavior).
    final targetAudio = configuredAudio?.call() ?? entry.check.audio;
    final grouped = <int, List<AnimeRelease>>{};
    for (final release in releases) {
      grouped.putIfAbsent(release.number, () => []).add(release);
    }
    final ordered = grouped.values.map((candidates) {
      for (final candidate in candidates) {
        if (candidate.audio == targetAudio) return candidate;
      }
      return candidates.reduce(
        (a, b) => a.audio.index <= b.audio.index ? a : b,
      );
    }).toList()..sort((a, b) => a.number.compareTo(b.number));

    final existing = <int>{};
    for (final task in tasks()) {
      if (task.state == TaskState.completed &&
          normalizeTitleKey(task.animeTitle) == entry.titleKey) {
        existing.add(task.episodeNumber);
      }
    }
    final plan = planWatchlistCheck(
      releases: ordered,
      downloadedNumbers: {...entry.downloadedEpisodeNumbers, ...reconciled},
      existingNumbers: existing,
    );

    // Backfill history for files/tasks that already exist (port §6 step 4,
    // acceptance criterion 8). This is done synchronously so the next check
    // can skip them even if their task or public file is later deleted.
    if (plan.alreadyDownloaded.isNotEmpty) {
      await _addHistory(entry, plan.alreadyDownloaded);
    }

    var queuedCount = 0;
    var presentCount = 0;
    if (plan.download.isNotEmpty) {
      final outcomes = await enqueueMany(target, plan.download);
      final pendingNumbers = <int>{};
      for (final outcome in outcomes) {
        // Count by ACTUAL enqueue outcome (swarm A4-13), not by plan size:
        // already-present/reactivated outcomes must not inflate newQueued.
        if (outcome.status == EnqueueStatus.alreadyPresent) {
          presentCount++;
        } else {
          queuedCount++;
        }
        // Listen for every new task, paused or queued. Only the default
        // (unpaused) path used to be missed, which broke sticky deletion skip.
        if (outcome.status == EnqueueStatus.queued ||
            outcome.status == EnqueueStatus.reactivated ||
            outcome.task.state == TaskState.paused) {
          pendingNumbers.add(outcome.task.episodeNumber);
          // Fire-and-forget: a check must not block on a multi-hour download.
          unawaited(_recordOnCompletion(entry, outcome.task.taskId));
        }
      }
      // Persist the sticky-history intent BEFORE relying on the in-memory
      // completion listener (swarm A4-15): if the process dies, the next
      // check reconciles pending episodes against completed tasks.
      if (pendingNumbers.isNotEmpty) {
        await _addPending(entry, pendingNumbers);
      }
    }
    return WatchlistCheckSummary(
      newQueued: queuedCount,
      alreadyPresent: plan.alreadyDownloaded.length + presentCount,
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

  /// One auto-relink attempt by normalized title (port D12). Uses the same
  /// shared lookup as the manual relink path (swarm A4-03).
  Future<bool> _autoRelink(WatchlistEntry entry) async {
    final results = await search(entry.anime.title.trim());
    final (candidate, status) = lookupRelinkCandidate(results, entry.anime);
    if (status != RelinkLookup.found || candidate == null) return false;
    await _mutate(
      (current) => current
          .map(
            (candidateEntry) => candidateEntry.matches(entry.anime)
                ? candidateEntry.copyWith(
                    anime: candidate,
                    titleMatchFallback: false,
                  )
                : candidateEntry,
          )
          .toList(),
    );
    return true;
  }

  static bool _isDeadEntry(Object error) {
    // A clearance challenge is never a dead entry. Everything else is
    // matched on its rendered message (swarm A4-03): the previous
    // AppException-only check meant generic transport errors whose text
    // says 404 never relinked.
    if (error is ChallengeRequiredException) return false;
    final text = error.toString().toLowerCase();
    return text.contains('404') ||
        text.contains('not found') ||
        text.contains('dead') ||
        text.contains('removed');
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
    final added = numbers.toSet();
    await _mutate(
      (current) => current
          .map(
            (candidate) => candidate.matches(entry.anime)
                ? candidate.copyWith(
                    downloadedEpisodeNumbers: {
                      ...candidate.downloadedEpisodeNumbers,
                      ...added,
                    },
                    pendingEpisodeNumbers: candidate.pendingEpisodeNumbers
                        .difference(added),
                  )
                : candidate,
          )
          .toList(),
    );
  }

  Future<void> _addPending(WatchlistEntry entry, Iterable<int> numbers) async {
    final added = numbers.toSet();
    await _mutate(
      (current) => current
          .map(
            (candidate) => candidate.matches(entry.anime)
                ? candidate.copyWith(
                    pendingEpisodeNumbers: {
                      ...candidate.pendingEpisodeNumbers,
                      ...added,
                    },
                  )
                : candidate,
          )
          .toList(),
    );
  }

  /// Reconciles persisted pending-history intent (swarm A4-15): episodes
  /// still backed by a live task stay pending; episodes with a completed
  /// task move to history; episodes whose tasks vanished or terminally
  /// failed drop back to queueable. Returns newly recorded episodes.
  Future<Set<int>> _reconcilePending(WatchlistEntry entry) async {
    final current = await loadWatchlist();
    WatchlistEntry? stored;
    for (final candidate in current) {
      if (candidate.matches(entry.anime) ||
          normalizeTitleKey(candidate.anime.title) == entry.titleKey) {
        stored = candidate;
        break;
      }
    }
    final pending = stored?.pendingEpisodeNumbers ?? const <int>{};
    if (pending.isEmpty) return const <int>{};

    final recorded = <int>{};
    final stillPending = <int>{};
    for (final episode in pending) {
      final episodeTasks = tasks()
          .where(
            (task) =>
                task.episodeNumber == episode &&
                normalizeTitleKey(task.animeTitle) == entry.titleKey,
          )
          .toList();
      if (episodeTasks.any((task) => task.state == TaskState.completed)) {
        recorded.add(episode);
      } else if (episodeTasks.any((task) => !task.isTerminal)) {
        stillPending.add(episode);
      }
    }
    await _mutate(
      (current) => current
          .map(
            (candidate) =>
                (candidate.matches(entry.anime) ||
                    normalizeTitleKey(candidate.anime.title) == entry.titleKey)
                ? candidate.copyWith(
                    downloadedEpisodeNumbers: {
                      ...candidate.downloadedEpisodeNumbers,
                      ...recorded,
                    },
                    pendingEpisodeNumbers: stillPending,
                  )
                : candidate,
          )
          .toList(),
    );
    return recorded;
  }

  Future<void> _touch(WatchlistEntry entry) async {
    await _mutate(
      (current) => current
          .map(
            (candidate) => candidate.matches(entry.anime)
                ? candidate.copyWith(lastCheckedAt: _clock())
                : candidate,
          )
          .toList(),
    );
  }

  /// Clears history for one entry (Reset history). Pending numbers are
  /// cleared too (2026-12-10): surviving pending intent would re-record
  /// completed episodes the user just reset at the next check.
  Future<void> resetHistory(WatchlistEntry entry) async {
    await _mutate(
      (current) => current
          .map(
            (candidate) => candidate.matches(entry.anime)
                ? candidate.copyWith(
                    downloadedEpisodeNumbers: const <int>{},
                    pendingEpisodeNumbers: const <int>{},
                  )
                : candidate,
          )
          .toList(),
    );
  }
}
