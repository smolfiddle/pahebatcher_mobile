import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/clearance_store.dart';
import 'package:pahebatcher/data/repositories/cloudflare_repository.dart';
import 'package:pahebatcher/domain/errors.dart';

class FakeClearanceStore implements ClearanceStore {
  Clearance? stored;

  @override
  Future<Clearance?> read() async => stored;

  @override
  Future<void> write(Clearance clearance) async {
    stored = clearance;
  }

  @override
  Future<void> clear() async {
    stored = null;
  }
}

void main() {
  late FakeClearanceStore store;
  late DateTime now;
  late KeystoreCloudflareRepository repository;

  setUp(() {
    store = FakeClearanceStore();
    now = DateTime(2026, 1, 1);
    repository = KeystoreCloudflareRepository(
      store: store,
      clearanceTtl: () => const Duration(hours: 24),
      clock: () => now,
    );
  });

  test('ensureClearance throws when nothing is stored', () async {
    expect(
      () => repository.ensureClearance(),
      throwsA(isA<ChallengeRequiredException>()),
    );
    expect(repository.hasValidClearance, isFalse);
  });

  test('saveFromWebView stores a non-manual clearance', () async {
    final saved = await repository.saveFromWebView(
      cookieValue: 'cookie-value',
      userAgent: 'ua-string',
    );

    expect(saved, isTrue);
    expect(store.stored?.manual, isFalse);

    final clearance = await repository.ensureClearance();
    expect(clearance.cookieValue, 'cookie-value');
    expect(clearance.userAgent, 'ua-string');
    expect(repository.hasValidClearance, isTrue);
  });

  test('manual entry wins over WebView capture without force', () async {
    await repository.setManual('manual-cookie', 'manual-ua');

    final stored = await repository.saveFromWebView(
      cookieValue: 'webview-cookie',
      userAgent: 'webview-ua',
    );

    expect(stored, isFalse);
    final clearance = await repository.current(force: true);
    expect(clearance?.cookieValue, 'manual-cookie');
    expect(clearance?.manual, isTrue);
  });

  test('forced WebView capture replaces the manual entry', () async {
    await repository.setManual('manual-cookie', 'manual-ua');
    final stored = await repository.saveFromWebView(
      cookieValue: 'webview-cookie',
      userAgent: 'webview-ua',
      force: true,
    );

    expect(stored, isTrue);
    final clearance = await repository.current(force: true);
    expect(clearance?.cookieValue, 'webview-cookie');
    expect(clearance?.manual, isFalse);
  });

  test('clearance expires after the TTL', () async {
    await repository.saveFromWebView(
      cookieValue: 'cookie-value',
      userAgent: 'ua-string',
    );
    expect(repository.hasValidClearance, isTrue);

    now = now.add(const Duration(hours: 25));
    expect(repository.hasValidClearance, isFalse);
    expect(await repository.current(), isNull);
  });

  test('invalidate drops stored clearance', () async {
    await repository.saveFromWebView(
      cookieValue: 'cookie-value',
      userAgent: 'ua-string',
    );
    await repository.invalidate();

    expect(store.stored, isNull);
    expect(repository.hasValidClearance, isFalse);
  });

  test('manual entry requires both fields', () async {
    expect(
      () => repository.setManual('', 'ua'),
      throwsA(isA<StorageException>()),
    );
    expect(
      () => repository.setManual('cookie', '   '),
      throwsA(isA<StorageException>()),
    );
  });
}
