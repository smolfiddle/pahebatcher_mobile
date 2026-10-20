import 'package:flutter/services.dart';

/// Native mediaPlayback foreground service that keeps the app process out of
/// Android's cached-app freezer while an external player uses the HLS proxy.
class StreamKeepAlive {
  const StreamKeepAlive();

  static const MethodChannel _channel = MethodChannel('pahebatcher/stream');

  Future<void> start(String title) async {
    final trimmed = title.trim();
    await _channel.invokeMethod<bool>('startStreamService', {
      'title': trimmed.isEmpty ? 'episode' : trimmed,
    });
  }

  Future<void> stop() async {
    try {
      await _channel.invokeMethod<bool>('stopStreamService');
    } on PlatformException {
      // Cleanup must never fail a stream teardown.
    } on MissingPluginException {
      // Non-Android test host.
    }
  }
}
