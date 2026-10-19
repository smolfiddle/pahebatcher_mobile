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
