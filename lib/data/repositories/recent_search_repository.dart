import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists the most recent successful search terms, newest first.
///
/// Kept separate from the query controller so a search can still run if the
/// history store is unavailable (e.g. a restored backup with no preferences).
class RecentSearchRepository {
  const RecentSearchRepository();

  static const _key = 'recent_searches_v1';
  static const _limit = 8;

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

  Future<List<String>> add(String query) async {
    final cleaned = _clean(query);
    if (cleaned.isEmpty) return load();
    final current = await load();
    final next = [
      cleaned,
      ...current.where(
        (entry) => entry.toLowerCase() != cleaned.toLowerCase(),
      ),
    ].take(_limit).toList();
    await _write(next);
    return next;
  }

  Future<List<String>> remove(String query) async {
    final current = await load();
    final next = current
        .where((entry) => entry.toLowerCase() != query.toLowerCase())
        .toList();
    await _write(next);
    return next;
  }

  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {
      // History is a convenience; never block search on it.
    }
  }

  Future<void> _write(List<String> values) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_key, values);
    } catch (_) {
      // History is a convenience; never block search on it.
    }
  }

  static String _clean(String query) {
    return query.trim().replaceAll(RegExp(r'\s+'), ' ');
  }
}
