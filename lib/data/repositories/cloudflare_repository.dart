import '../../domain/errors.dart';
import 'clearance_store.dart';

/// Contract from the specification (Appendix C), extended with the
/// operations the HTTP client needs for FR-2.4 and INV-5 handling.
abstract class CloudflareRepository {
  Future<Clearance> ensureClearance({bool force = false});
  Future<void> setManual(String cookie, String userAgent);
  bool get hasValidClearance;
  Future<Clearance?> current({bool force = false});
  Future<void> invalidate();
}

class KeystoreCloudflareRepository implements CloudflareRepository {
  KeystoreCloudflareRepository({
    required ClearanceStore store,
    required Duration Function() clearanceTtl,
    DateTime Function()? clock,
  }) : _store = store,
       _clearanceTtl = clearanceTtl,
       _clock = clock ?? DateTime.now;

  final ClearanceStore _store;
  final Duration Function() _clearanceTtl;
  final DateTime Function() _clock;

  Clearance? _cached;

  @override
  bool get hasValidClearance {
    final cached = _cached;
    if (cached == null) return false;
    return cached.isValid(_clearanceTtl(), now: _clock());
  }

  @override
  Future<Clearance?> current({bool force = false}) async {
    if (!force && hasValidClearance) return _cached;
    _cached = null;
    final stored = await _store.read();
    if (stored == null) return null;
    if (!stored.isValid(_clearanceTtl(), now: _clock())) {
      return null;
    }
    _cached = stored;
    return stored;
  }

  /// A 403 means the cookie is dead. Drop it so the next request re-solves.
  @override
  Future<void> invalidate() async {
    _cached = null;
    await _store.clear();
  }

  /// Manual entry wins over WebView capture (FR-2.6). A WebView capture is
  /// only stored when nothing manual is present unless [force] is set.
  Future<bool> saveFromWebView({
    required String cookieValue,
    required String userAgent,
    bool force = false,
  }) async {
    final existing = await _store.read();
    if (!force && (existing?.manual ?? false)) {
      return false;
    }
    final clearance = Clearance(
      cookieValue: cookieValue,
      userAgent: userAgent,
      capturedAt: _clock(),
    );
    await _store.write(clearance);
    _cached = clearance;
    return true;
  }

  @override
  Future<void> setManual(String cookie, String userAgent) async {
    if (cookie.trim().isEmpty || userAgent.trim().isEmpty) {
      throw const StorageException(
        'Manual clearance needs both a cookie value and a User-Agent',
      );
    }
    final clearance = Clearance(
      cookieValue: cookie.trim(),
      userAgent: userAgent.trim(),
      capturedAt: _clock(),
      manual: true,
    );
    await _store.write(clearance);
    _cached = clearance;
  }

  @override
  Future<Clearance> ensureClearance({bool force = false}) async {
    final clearance = await current(force: force);
    if (clearance == null) {
      throw const ChallengeRequiredException();
    }
    return clearance;
  }
}
