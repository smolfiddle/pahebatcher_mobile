import 'dart:io';

import 'package:flutter/services.dart';

/// Publishes completed episodes to the phone's public Download folder through
/// MediaStore (Android 10+). Older devices fall back to a direct copy.
class DownloadDestination {
  const DownloadDestination();

  static const MethodChannel _channel = MethodChannel('pahebatcher/player');

  Future<Uri?> publish(
    File source, {
    required String folder,
    String mimeType = 'video/mp4',
  }) async {
    try {
      final saved = await _channel.invokeMethod<String>('saveDownload', {
        'path': source.path,
        'folder': folder,
        'mimeType': mimeType,
      });
      return saved == null ? null : Uri.parse(saved);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> deletePublished(Uri uri) async {
    try {
      final deleted = await _channel.invokeMethod<bool>('deleteDownload', {
        'uri': uri.toString(),
      });
      return deleted ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
