import 'dart:io';

import 'package:flutter/services.dart';

class PlayerOpenResult {
  const PlayerOpenResult({required this.ok, this.message});

  final bool ok;
  final String? message;
}

/// Opens a downloaded file in the user's chosen external player. Android
/// always shows the app chooser (spec 8.4 amendment, 2026-10-20).
class ExternalPlayer {
  const ExternalPlayer();

  static const MethodChannel _channel = MethodChannel('pahebatcher/player');

  Future<PlayerOpenResult> openFile(String path) async {
    if (!await File(path).exists()) {
      return const PlayerOpenResult(ok: false, message: 'File not found');
    }
    try {
      final opened = await _channel.invokeMethod<bool>('open', {'path': path});
      if (opened == true) return const PlayerOpenResult(ok: true);
      return const PlayerOpenResult(
        ok: false,
        message: 'No player handled the file',
      );
    } on PlatformException catch (error) {
      return PlayerOpenResult(
        ok: false,
        message: error.message ?? 'Could not open player',
      );
    } on MissingPluginException {
      return const PlayerOpenResult(
        ok: false,
        message: 'Player picker unavailable',
      );
    }
  }
}
