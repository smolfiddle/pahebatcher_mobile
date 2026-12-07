class TtlCache<K, V> {
  TtlCache({
    required this.ttl,
    DateTime Function()? clock,
    Duration Function()? ttlOverride,
    this.maxEntries = 256,
  }) : _ttlOverride = ttlOverride,
       _clock = clock ?? DateTime.now;

  final Duration ttl;

  /// Hard bound (swarm A4-16): eviction previously happened only on access,
  /// so distinct keys accumulated for the app's lifetime. Insertion-order
  /// eviction of the eldest entry when full.
  final int maxEntries;

  /// Live TTL source (P6.5 ARCH-15): when provided, each lookup reads the
  /// current TTL so config changes apply without rebuilding the cache.
  final Duration Function()? _ttlOverride;

  Duration get effectiveTtl => _ttlOverride?.call() ?? ttl;

  final DateTime Function() _clock;
  final Map<K, _CacheEntry<V>> _entries = {};

  int get length => _entries.length;

  V? get(K key) {
    final entry = _entries[key];
    if (entry == null) return null;
    if (_clock().difference(entry.storedAt) > effectiveTtl) {
      _entries.remove(key);
      return null;
    }
    return entry.value;
  }

  void set(K key, V value) {
    final isNewKey = !_entries.containsKey(key);
    _entries[key] = _CacheEntry(value: value, storedAt: _clock());
    if (isNewKey) {
      while (_entries.length > maxEntries) {
        _entries.remove(_entries.keys.first);
      }
    }
  }

  void invalidate([K? key]) {
    if (key == null) {
      _entries.clear();
    } else {
      _entries.remove(key);
    }
  }
}

class _CacheEntry<V> {
  const _CacheEntry({required this.value, required this.storedAt});

  final V value;
  final DateTime storedAt;
}
