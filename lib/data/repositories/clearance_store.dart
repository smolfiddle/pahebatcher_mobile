import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class Clearance {
  const Clearance({
    required this.cookieValue,
    required this.userAgent,
    required this.capturedAt,
    this.manual = false,
  });

  final String cookieValue;
  final String userAgent;
  final DateTime capturedAt;
  final bool manual;

  bool isValid(Duration ttl, {required DateTime now}) {
    return now.difference(capturedAt) < ttl && cookieValue.isNotEmpty;
  }
}

abstract class ClearanceStore {
  Future<Clearance?> read();
  Future<void> write(Clearance clearance);
  Future<void> clear();
}

class SecureClearanceStore implements ClearanceStore {
  SecureClearanceStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _cookieKey = 'cf_clearance_value';
  static const String _userAgentKey = 'cf_clearance_user_agent';
  static const String _capturedAtKey = 'cf_clearance_captured_at';
  static const String _manualKey = 'cf_clearance_is_manual';

  final FlutterSecureStorage _storage;

  @override
  Future<Clearance?> read() async {
    final cookie = await _storage.read(key: _cookieKey);
    final userAgent = await _storage.read(key: _userAgentKey);
    final capturedAt = await _storage.read(key: _capturedAtKey);
    if (cookie == null || userAgent == null || capturedAt == null) {
      return null;
    }
    final parsedAt = DateTime.tryParse(capturedAt);
    if (parsedAt == null) return null;
    final manual = await _storage.read(key: _manualKey) == 'true';
    return Clearance(
      cookieValue: cookie,
      userAgent: userAgent,
      capturedAt: parsedAt,
      manual: manual,
    );
  }

  @override
  Future<void> write(Clearance clearance) async {
    await _storage.write(key: _cookieKey, value: clearance.cookieValue);
    await _storage.write(key: _userAgentKey, value: clearance.userAgent);
    await _storage.write(
      key: _capturedAtKey,
      value: clearance.capturedAt.toIso8601String(),
    );
    await _storage.write(key: _manualKey, value: clearance.manual.toString());
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: _cookieKey);
    await _storage.delete(key: _userAgentKey);
    await _storage.delete(key: _capturedAtKey);
    await _storage.delete(key: _manualKey);
  }
}
