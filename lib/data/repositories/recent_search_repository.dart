import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists the most recent successful search terms, newest first.
///
/// Kept separate from the query controller so a search can still run if the
/// history store is unavailable (e.g. a restored backup with no preferences).
class RecentSearchRepository {
  RecentSearchRepository();

  static const _key = 'recent_searches_v1';
  static const _limit = 8;

  /// Serializes mutations (swarm A4-14): rapid successive adds previously
  /// raced load→write and lost entries (last writer won).
  Future<void> _chain = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _chain.then((_) => action());
    _chain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<List<String>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final values = prefs.getStringList(_key) ?? const <String>[];
      if (kDebugMode) debugPrint('RecentSearch load: ${values.length}');
      return values;
    } catch (error) {
      if (kDebugMode) debugPrint('RecentSearch load failed: $error');
      return const <String>[];
    }
  }

  Future<List<String>> add(String query) {
    final cleaned = _clean(query);
    if (cleaned.isEmpty) return load();
    return _serialized(() async {
      final current = await load();
      final next = [
        cleaned,
        ...current.where(
          (entry) => entry.toLowerCase() != cleaned.toLowerCase(),
        ),
      ].take(_limit).toList();
      // Return what is actually persisted: on write failure, reload rather
      // than claiming a history that was never saved (swarm A4-14).
      return await _write(next) ? next : load();
    });
  }

  Future<List<String>> remove(String query) {
    return _serialized(() async {
      final current = await load();
      final next = current
          .where((entry) => entry.toLowerCase() != query.toLowerCase())
          .toList();
      return await _write(next) ? next : load();
    });
  }

  Future<void> clear() {
    return _serialized(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_key);
      } catch (_) {
        // History is a convenience; never block search on it.
      }
    });
  }

  Future<bool> _write(List<String> values) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setStringList(_key, values);
    } catch (_) {
      // History is a convenience; never block search on it.
      return false;
    }
  }

  static String _clean(String query) {
    return query.trim().replaceAll(RegExp(r'\s+'), ' ');
  }
}
