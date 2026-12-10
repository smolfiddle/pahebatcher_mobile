import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/title_key.dart';

/// Persists watched-episode keys (2026-12-10, spec 6.4 FR-4.5 amendment):
/// `"<normalized title>|<episode>"`, see [watchedEpisodeKey].
///
/// Mirrors [RecentSearchRepository]: SharedPreferences string list, writes
/// serialized through one chain so rapid successive auto-marks can never
/// lose each other (load→write races), and failures reload instead of
/// claiming a save that never landed. Watched state is an indicator only
/// (2026-12-10 owner revision: no manual toggle — AniList is the tracking
/// surface): a failed auto-mark must never block playback, so callers
/// swallow errors here.
class WatchedRepository {
  WatchedRepository();

  static const _key = 'watched_episodes_v1';

  Future<void> _chain = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _chain.then((_) => action());
    _chain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<Set<String>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final values = prefs.getStringList(_key) ?? const <String>[];
      if (kDebugMode) debugPrint('Watched load: ${values.length}');
      return values.toSet();
    } catch (error) {
      if (kDebugMode) debugPrint('Watched load failed: $error');
      return const <String>{};
    }
  }

  /// Sets one episode's watched state and returns what was actually
  /// persisted (reloaded on write failure).
  Future<Set<String>> setWatched(
    String title,
    int episodeNumber,
    bool watched,
  ) {
    if (episodeNumber <= 0) return load();
    final key = watchedEpisodeKey(title, episodeNumber);
    return _serialized(() async {
      final current = await load();
      final next = watched
          ? {...current, key}
          : current.where((entry) => entry != key).toSet();
      return await _write(next) ? next : load();
    });
  }

  Future<Set<String>> markWatched(String title, int episodeNumber) =>
      setWatched(title, episodeNumber, true);

  Future<Set<String>> markUnwatched(String title, int episodeNumber) =>
      setWatched(title, episodeNumber, false);

  /// Batch form for select-mode marking: applies subject's watched state to
  /// every number in one serialized write. Returns the persisted set.
  Future<Set<String>> setWatchedMany(
    String title,
    Iterable<int> episodeNumbers,
    bool watched,
  ) {
    final numbers = episodeNumbers.where((n) => n > 0).toSet();
    if (numbers.isEmpty) return load();
    return _serialized(() async {
      final current = await load();
      final next = {...current};
      for (final number in numbers) {
        final key = watchedEpisodeKey(title, number);
        if (watched) {
          next.add(key);
        } else {
          next.remove(key);
        }
      }
      return await _write(next) ? next : load();
    });
  }

  Future<bool> _write(Set<String> values) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final sorted = values.toList()..sort();
      return await prefs.setStringList(_key, sorted);
    } catch (_) {
      // Watched state is a convenience; never block playback on it.
      return false;
    }
  }
}
