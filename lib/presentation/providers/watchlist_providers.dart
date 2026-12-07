import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
import '../../data/repositories/watchlist_repository.dart';
import '../../data/services/watchlist_check_service.dart';
import 'config_providers.dart';
import 'download_providers.dart';
import '../../domain/title_key.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/watchlist_entry.dart';
import 'network_providers.dart';

final watchlistRepositoryProvider = Provider<WatchlistRepository>((ref) {
  return WatchlistRepository();
});

final watchlistCheckServiceProvider = FutureProvider<WatchlistCheckService>((
  ref,
) async {
  final animePahe = ref.watch(animePaheRepositoryProvider);
  final downloads = await ref.watch(downloadRepositoryProvider.future);
  final watchlist = ref.watch(watchlistRepositoryProvider);
  return WatchlistCheckService(
    fetchAnime: (sessionId, {page = 1, titleHint}) =>
        animePahe.fetchAnime(sessionId, page: page, titleHint: titleHint),
    search: (query) => animePahe.search(query),
    tasks: () => downloads.tasks,
    queuePaused: () => downloads.queuePaused,
    enqueueMany: (anime, releases) => downloads.enqueueMany(anime, releases),
    watchTask: (taskId) => downloads.watchTask(taskId),
    loadWatchlist: () => watchlist.load(),
    saveWatchlist: (entries) => watchlist.save(entries),
    // V1 inherits the check audio from AppConfig (spec 6.8 amendment),
    // read live so a Settings change applies to the next check.
    configuredAudio: () =>
        ref.read(configControllerProvider).valueOrNull?.audio,
  );
});

final watchlistControllerProvider =
    StateNotifierProvider<
      WatchlistController,
      AsyncValue<List<WatchlistEntry>>
    >((ref) {
      return WatchlistController(
        ref.watch(watchlistRepositoryProvider),
        ref.watch(animePaheRepositoryProvider),
        ref.watch(watchlistCheckServiceProvider).valueOrNull,
      );
    });

/// Outcome of a relink attempt.
enum RelinkStatus {
  /// Exactly one match found; session updated.
  relinked,

  /// No matching title found.
  notFound,

  /// Multiple matches; ambiguous.
  ambiguous,

  /// Title is unknown or placeholder; cannot search.
  unknownTitle,
}

class RelinkResult {
  const RelinkResult({required this.status, this.newSessionId});

  final RelinkStatus status;
  final String? newSessionId;
}

class WatchlistController
    extends StateNotifier<AsyncValue<List<WatchlistEntry>>> {
  WatchlistController(this._repository, this._animePahe, [this._checkService])
    : super(const AsyncValue.loading()) {
    _load();
  }

  final WatchlistCheckService? _checkService;

  final WatchlistRepository _repository;
  final AnimePaheRepository _animePahe;

  Future<void> _load() async {
    try {
      final entries = await _repository.load();
      if (!mounted) return;
      state = AsyncValue.data(entries);
    } catch (error, stack) {
      if (!mounted) return;
      state = AsyncValue.error(error, stack);
    }
  }

  bool contains(Anime anime) {
    final entries = state.valueOrNull ?? const <WatchlistEntry>[];
    return entries.any((entry) => entry.matches(anime));
  }

  /// Adds [anime] when absent and removes it when present. Returns true when
  /// the series was added.
  Future<bool> toggle(Anime anime) async {
    final current = state.valueOrNull ?? const <WatchlistEntry>[];
    final existing = current.where((entry) => entry.matches(anime)).toList();
    final added = existing.isEmpty;
    final next = added
        ? [WatchlistEntry(anime: anime, addedAt: DateTime.now()), ...current]
        : current
              .where((entry) => !entry.matches(anime))
              .toList(growable: false);
    final previous = state;
    state = AsyncValue.data(next);
    try {
      await _repository.save(next);
    } catch (_) {
      state = previous;
      rethrow;
    }
    return added;
  }

  /// Attempts to find a new session for [anime] by searching its title.
  ///
  /// AnimePahe rotates session IDs on re-upload; the old URL returns 404
  /// but searching by title finds the replacement. Matches are exact after
  /// title normalization (port of upstream `_find_single_new_session`).
  Future<RelinkResult> relink(Anime anime) async {
    final title = anime.title.trim();
    if (title.isEmpty || title == anime.sessionId || _is404Title(title)) {
      return const RelinkResult(status: RelinkStatus.unknownTitle);
    }

    final results = await _animePahe.search(title);
    final normalizedTarget = normalizeTitleKey(title);
    final candidates = <Anime>[];
    for (final result in results) {
      if (result.sessionId == anime.sessionId) continue;
      if (normalizeTitleKey(result.title) == normalizedTarget) {
        candidates.add(result);
      }
    }

    if (candidates.isEmpty) {
      return const RelinkResult(status: RelinkStatus.notFound);
    }
    if (candidates.length > 1) {
      return const RelinkResult(status: RelinkStatus.ambiguous);
    }

    final replacement = candidates.first;
    final current = state.valueOrNull ?? const <WatchlistEntry>[];
    final next = current.map((entry) {
      if (!entry.matches(anime)) return entry;
      return WatchlistEntry(
        anime: replacement,
        addedAt: entry.addedAt,
        check: entry.check,
        lastCheckedAt: entry.lastCheckedAt,
        downloadedEpisodeNumbers: entry.downloadedEpisodeNumbers,
      );
    }).toList();

    final previous = state;
    state = AsyncValue.data(next);
    try {
      await _repository.save(next);
    } catch (_) {
      state = previous;
      rethrow;
    }
    return RelinkResult(
      status: RelinkStatus.relinked,
      newSessionId: replacement.sessionId,
    );
  }

  /// Runs Check now for [entries] (or all when null) and refreshes state.
  Future<WatchlistCheckSummary> checkNow({
    List<WatchlistEntry>? entries,
  }) async {
    final service = _checkService;
    if (service == null) return const WatchlistCheckSummary(failed: 1);
    final targets = entries ?? state.valueOrNull ?? const <WatchlistEntry>[];
    final summary = await service.check(targets);
    await _load();
    return summary;
  }

  /// Foreground auto-check for stale opted-in entries (port spec §7).
  Future<void> autoCheckIfStale() async {
    final service = _checkService;
    if (service == null) return;
    final entries = state.valueOrNull ?? const <WatchlistEntry>[];
    if (entries.isEmpty) return;
    await service.check(entries, autoOnly: true);
    await _load();
  }

  Future<void> toggleAutoDownload(WatchlistEntry entry) async {
    final current = state.valueOrNull ?? const <WatchlistEntry>[];
    final next = current.map((candidate) {
      if (!candidate.matches(entry.anime)) return candidate;
      return candidate.copyWith(
        check: candidate.check.copyWith(
          autoDownload: !candidate.check.autoDownload,
        ),
      );
    }).toList();
    final previous = state;
    state = AsyncValue.data(next);
    try {
      await _repository.save(next);
    } catch (_) {
      state = previous;
      rethrow;
    }
  }

  Future<void> resetHistory(WatchlistEntry entry) async {
    await _checkService?.resetHistory(entry);
    await _load();
  }

  static bool _is404Title(String title) {
    final low = title.toLowerCase();
    return low.contains('404') ||
        low.contains('oops') ||
        low.contains('not found');
  }
}
