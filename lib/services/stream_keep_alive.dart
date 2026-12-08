import 'dart:async';

import 'package:flutter/services.dart';

/// Native mediaPlayback foreground service that keeps the app process out of
/// Android's cached-app freezer while an external player uses the HLS proxy.
class StreamKeepAlive {
  const StreamKeepAlive();

  static const MethodChannel _channel = MethodChannel('pahebatcher/stream');

  /// Registers a handler for the notification's Stop action. The native Stop
  /// button re-enters MainActivity, which invokes this method so the Dart
  /// stream session can tear down proxy, service and banner together.
  void listenForNotificationStop(VoidCallback onStop) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stopStreamFromNotification') onStop();
    });
  }

  Future<void> start(String title) async {
    final trimmed = title.trim();
    try {
      await _channel
          .invokeMethod<bool>('startStreamService', {
            'title': trimmed.isEmpty ? 'episode' : trimmed,
          })
          .timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // Bounded like stop(): a wedged channel must not hang proxy start
      // (and with it the session lock) forever.
    }
  }

  Future<void> stop() async {
    // Bounded + one retry (Stage-7/8 device finding): if the first call
    // wedges behind a busy platform thread, a second attempt after the
    // first times out usually lands; either way teardown proceeds.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _channel
            .invokeMethod<bool>('stopStreamService')
            .timeout(const Duration(seconds: 5));
        return;
      } on TimeoutException {
        continue;
      } on PlatformException {
        return;
      } on MissingPluginException {
        return;
      }
    }
  }
}
