import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/cache/ttl_cache.dart';

void main() {
  test('stores and returns values within the TTL', () {
    var now = DateTime(2026, 1, 1);
    final cache = TtlCache<String, int>(
      ttl: const Duration(minutes: 15),
      clock: () => now,
    );

    cache.set('a', 1);
    expect(cache.get('a'), 1);

    now = now.add(const Duration(minutes: 14));
    expect(cache.get('a'), 1);
  });

  test('expires entries after the TTL and evicts them', () {
    var now = DateTime(2026, 1, 1);
    final cache = TtlCache<String, int>(
      ttl: const Duration(minutes: 15),
      clock: () => now,
    );

    cache.set('a', 1);
    now = now.add(const Duration(minutes: 16));

    expect(cache.get('a'), isNull);
    expect(cache.length, 0);
  });

  test('bound evicts eldest entries beyond maxEntries (A4-16)', () {
    final cache = TtlCache<String, int>(
      ttl: const Duration(hours: 1),
      maxEntries: 2,
    );
    cache.set('a', 1);
    cache.set('b', 2);
    cache.set('c', 3);
    expect(cache.length, 2);
    expect(cache.get('a'), isNull);
    expect(cache.get('b'), 2);
    expect(cache.get('c'), 3);
    // Re-setting an existing key does not evict.
    cache.set('b', 22);
    expect(cache.length, 2);
    expect(cache.get('b'), 22);
  });

  test('live ttlOverride wins over the static ttl (A4-16)', () {
    var now = DateTime(2026, 1, 1);
    var override = const Duration(minutes: 30);
    final cache = TtlCache<String, int>(
      ttl: const Duration(minutes: 15),
      ttlOverride: () => override,
      clock: () => now,
    );
    cache.set('a', 1);
    now = now.add(const Duration(minutes: 20));
    // Static TTL (15m) has passed but the override (30m) has not.
    expect(cache.get('a'), 1);
    override = const Duration(minutes: 10);
    expect(cache.get('a'), isNull);
  });

  test('invalidate removes one key or everything', () {
    final cache = TtlCache<String, int>(ttl: const Duration(minutes: 15));

    cache.set('a', 1);
    cache.set('b', 2);
    cache.invalidate('a');
    expect(cache.get('a'), isNull);
    expect(cache.get('b'), 2);

    cache.invalidate();
    expect(cache.length, 0);
  });
}
