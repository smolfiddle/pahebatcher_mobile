import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
import '../../data/repositories/watchlist_repository.dart';
import '../../data/services/watchlist_check_service.dart';
import 'config_providers.dart';
import 'download_providers.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/watchlist_entry.dart';
import '../../domain/watchlist_relink.dart';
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
    // Serialized mutations share the repository write chain (swarm A4-01).
    mutateWatchlist: (transform) => watchlist.update(transform),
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
        )
        // Live resolution at call time (swarm A4-11): the snapshot above is
        // null until the download repository future resolves, which made
        // early checkNow calls fail spuriously.
        ..checkServiceLoader = () async {
          try {
            // Bounded wait (swarm A4-11 follow-up): the service future
            // resolves after download-repository restore (real IO). In
            // production that is fast; the bound keeps a wedged restore
            // from hanging Check now / the auto-check spinner forever.
            return await ref
                .read(watchlistCheckServiceProvider.future)
                .timeout(const Duration(seconds: 10));
          } catch (_) {
            return null;
          }
        };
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

  /// Live service loader, injected by the provider factory (Dart forbids
  /// mixing optional-positional and named parameters in one list, and the
  /// positional snapshot slot is kept for direct test construction).
  Future<WatchlistCheckService?> Function()? _checkServiceLoader;

  set checkServiceLoader(Future<WatchlistCheckService?> Function()? loader) =>
      _checkServiceLoader = loader;

  /// Snapshot first, live loader second (swarm A4-11): the service future
  /// resolves after the download repository, so a construction-time
  /// snapshot alone made early checkNow calls fail spuriously.
  Future<WatchlistCheckService?> _resolveService() async {
    final immediate = _checkService;
    if (immediate != null) return immediate;
    final loader = _checkServiceLoader;
    if (loader == null) return null;
    return loader();
  }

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
  /// the series was added. Goes through the repository's serialized
  /// [WatchlistRepository.update] transaction (swarm A4-01) so a concurrent
  /// check-service history write can never be lost.
  Future<bool> toggle(Anime anime) async {
    final previous = state;
    bool? added;
    try {
      final saved = await _repository.update((current) {
        final exists = current.any((entry) => entry.matches(anime));
        added = !exists;
        return exists
            ? current
                  .where((entry) => !entry.matches(anime))
                  .toList(growable: false)
            : [
                WatchlistEntry(anime: anime, addedAt: DateTime.now()),
                ...current,
              ];
      });
      state = AsyncValue.data(saved);
    } catch (_) {
      state = previous;
      rethrow;
    }
    return added ?? false;
  }

  /// Attempts to find a new session for [anime] by searching its title.
  ///
  /// AnimePahe rotates session IDs on re-upload; the old URL returns 404
  /// but searching by title finds the replacement. Matches are exact after
  /// title normalization (port of upstream `_find_single_new_session`).
  Future<RelinkResult> relink(Anime anime) async {
    if (isPlaceholderWatchlistTitle(anime.title.trim()) ||
        anime.title.trim().isEmpty ||
        anime.title.trim() == anime.sessionId) {
      return const RelinkResult(status: RelinkStatus.unknownTitle);
    }

    final results = await _animePahe.search(anime.title.trim());
    // Shared lookup with the check service's auto-relink (swarm A4-03).
    final (replacement, lookup) = lookupRelinkCandidate(results, anime);
    switch (lookup) {
      case RelinkLookup.unknownTitle:
        return const RelinkResult(status: RelinkStatus.unknownTitle);
      case RelinkLookup.notFound:
        return const RelinkResult(status: RelinkStatus.notFound);
      case RelinkLookup.ambiguous:
        return const RelinkResult(status: RelinkStatus.ambiguous);
      case RelinkLookup.found:
        break;
    }
    final found = replacement!;

    final previous = state;
    try {
      final saved = await _repository.update(
        (current) => current
            .map(
              (entry) => entry.matches(anime)
                  ? entry.copyWith(anime: found, titleMatchFallback: false)
                  : entry,
            )
            .toList(),
      );
      state = AsyncValue.data(saved);
    } catch (_) {
      state = previous;
      rethrow;
    }
    return RelinkResult(
      status: RelinkStatus.relinked,
      newSessionId: found.sessionId,
    );
  }

  /// Runs Check now for [entries] (or all when null) and refreshes state.
  Future<WatchlistCheckSummary> checkNow({
    List<WatchlistEntry>? entries,
  }) async {
    final service = await _resolveService();
    if (service == null) return const WatchlistCheckSummary(failed: 1);
    final targets = entries ?? state.valueOrNull ?? const <WatchlistEntry>[];
    final summary = await service.check(targets);
    await _load();
    return summary;
  }

  /// Foreground auto-check for stale opted-in entries (port spec §7).
  Future<void> autoCheckIfStale() async {
    final service = await _resolveService();
    if (service == null) return;
    final entries = state.valueOrNull ?? const <WatchlistEntry>[];
    if (entries.isEmpty) return;
    await service.check(entries, autoOnly: true);
    await _load();
  }

  Future<void> toggleAutoDownload(WatchlistEntry entry) async {
    final previous = state;
    try {
      final saved = await _repository.update(
        (current) => current
            .map(
              (candidate) => candidate.matches(entry.anime)
                  ? candidate.copyWith(
                      check: candidate.check.copyWith(
                        autoDownload: !candidate.check.autoDownload,
                      ),
                    )
                  : candidate,
            )
            .toList(),
      );
      state = AsyncValue.data(saved);
    } catch (_) {
      state = previous;
      rethrow;
    }
  }

  Future<void> resetHistory(WatchlistEntry entry) async {
    final service = await _resolveService();
    await service?.resetHistory(entry);
    await _load();
  }
}
