class TtlCache<K, V> {
  TtlCache({
    required this.ttl,
    DateTime Function()? clock,
    Duration Function()? ttlOverride,
  }) : _ttlOverride = ttlOverride,
       _clock = clock ?? DateTime.now;

  final Duration ttl;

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
    _entries[key] = _CacheEntry(value: value, storedAt: _clock());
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
