import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
import '../../data/repositories/watchlist_repository.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/watchlist_entry.dart';
import 'network_providers.dart';

final watchlistRepositoryProvider = Provider<WatchlistRepository>((ref) {
  return WatchlistRepository();
});

final watchlistControllerProvider =
    StateNotifierProvider<
      WatchlistController,
      AsyncValue<List<WatchlistEntry>>
    >((ref) {
      return WatchlistController(
        ref.watch(watchlistRepositoryProvider),
        ref.watch(animePaheRepositoryProvider),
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
  WatchlistController(this._repository, this._animePahe)
    : super(const AsyncValue.loading()) {
    _load();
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
    final normalizedTarget = _normalizeTitle(title);
    final candidates = <Anime>[];
    for (final result in results) {
      if (result.sessionId == anime.sessionId) continue;
      if (_normalizeTitle(result.title) == normalizedTarget) {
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

  static String _normalizeTitle(String title) {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'[^\w\s]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static bool _is404Title(String title) {
    final low = title.toLowerCase();
    return low.contains('404') || low.contains('oops') || low.contains('not found');
  }
}
