import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/watchlist_repository.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/watchlist_entry.dart';

final watchlistRepositoryProvider = Provider<WatchlistRepository>((ref) {
  return WatchlistRepository();
});

final watchlistControllerProvider =
    StateNotifierProvider<
      WatchlistController,
      AsyncValue<List<WatchlistEntry>>
    >((ref) {
      return WatchlistController(ref.watch(watchlistRepositoryProvider));
    });

class WatchlistController
    extends StateNotifier<AsyncValue<List<WatchlistEntry>>> {
  WatchlistController(this._repository) : super(const AsyncValue.loading()) {
    _load();
  }

  final WatchlistRepository _repository;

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
}
