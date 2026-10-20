import 'dart:io';

import 'package:flutter/services.dart';

class PlayerOpenResult {
  const PlayerOpenResult({required this.ok, this.message});

  final bool ok;
  final String? message;
}

/// Opens a downloaded file or MediaStore URI in the user's chosen external
/// player. Android always shows the app chooser (spec 8.4 amendment,
/// 2026-10-20).
class ExternalPlayer {
  const ExternalPlayer();

  static const MethodChannel _channel = MethodChannel('pahebatcher/player');

  Future<PlayerOpenResult> openFile(String location) async {
    var uri = Uri.tryParse(location);
    if (uri == null) {
      return const PlayerOpenResult(ok: false, message: 'Invalid file');
    }
    if (uri.scheme.isEmpty) uri = Uri.file(location);
    if (uri.scheme == 'file' && !await File(uri.toFilePath()).exists()) {
      return const PlayerOpenResult(ok: false, message: 'File not found');
    }
    return _open('open', uri, 'No player handled the file');
  }

  /// Hands a local HLS proxy URL to mpv. mpv is the only supported stream
  /// player; other players stall or reject the proxy stream (spec 8.4
  /// amendment, 2026-10-20).
  Future<PlayerOpenResult> openStream(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return const PlayerOpenResult(ok: false, message: 'Invalid stream URL');
    }
    return _open('openStream', uri, 'No player handled the stream');
  }

  Future<PlayerOpenResult> _open(
    String method,
    Uri uri,
    String noHandlerMessage,
  ) async {
    try {
      final opened = await _channel.invokeMethod<bool>(method, {
        'uri': uri.toString(),
      });
      if (opened == true) return const PlayerOpenResult(ok: true);
      return PlayerOpenResult(ok: false, message: noHandlerMessage);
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
