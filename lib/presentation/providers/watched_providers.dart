import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/watched_repository.dart';
import '../../domain/title_key.dart';

final watchedRepositoryProvider = Provider<WatchedRepository>((ref) {
  return WatchedRepository();
});

/// Watched-episode keys (`"<title>|<ep>"`), loaded once and kept in memory.
/// Tiles `select` a single key so one mark does not rebuild every row.
class WatchedController extends StateNotifier<Set<String>> {
  WatchedController(this._repository) : super(const <String>{}) {
    _load();
  }

  final WatchedRepository _repository;

  Future<void> _load() async {
    final values = await _repository.load();
    if (mounted) state = values;
  }

  bool isWatched(String title, int episodeNumber) =>
      isWatchedEpisode(state, title, episodeNumber);

  /// Marks an episode watched after playback actually started
  /// (indicator-only since the 2026-12-10 owner revision: no manual
  /// toggle anywhere — AniList is the deliberate tracking surface).
  /// Never throws into the playback path: a persistence failure is
  /// log-only there.
  Future<void> markWatchedQuietly(String title, int episodeNumber) async {
    try {
      final saved = await _repository.markWatched(title, episodeNumber);
      if (mounted) state = saved;
    } catch (_) {
      // Convenience only; playback already succeeded.
    }
  }

  /// How many of [episodeNumbers] are watched for [title].
  int watchedCount(String title, Iterable<int> episodeNumbers) =>
      episodeNumbers.where((n) => isWatched(title, n)).length;
}

final watchedProvider = StateNotifierProvider<WatchedController, Set<String>>((
  ref,
) {
  return WatchedController(ref.watch(watchedRepositoryProvider));
});

/// Per-episode watched lookup for list tiles: rebuilds only when this
/// episode's own mark changes.
final watchedEpisodeProvider = Provider.family<bool, String>((ref, key) {
  return ref.watch(watchedProvider).contains(key);
});
