import 'dart:io';

import 'package:flutter/services.dart';

/// A file that already exists in the public Downloads folder.
class PublishedDownload {
  const PublishedDownload({required this.uri, required this.displayName});

  final Uri uri;
  final String displayName;
}

/// Publishes completed episodes to the phone's public Download folder through
/// MediaStore (Android 10+). Older devices fall back to a direct copy.
class DownloadDestination {
  const DownloadDestination();

  static const MethodChannel _channel = MethodChannel('pahebatcher/player');

  Future<Uri?> publish(
    File source, {
    required String folder,
    String mimeType = 'video/mp4',
    String? owner,
  }) async {
    try {
      final saved = await _channel.invokeMethod<String>('saveDownload', {
        'path': source.path,
        'folder': folder,
        'mimeType': mimeType,
        'owner': owner,
      });
      return saved == null ? null : Uri.parse(saved);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Finds an already-published episode without downloading it again. The
  /// search also matches MediaStore's "name (1).mp4" duplicates left by older
  /// builds, so those are reused instead of creating another copy.
  Future<PublishedDownload?> find({
    required String folder,
    required String displayName,
  }) async {
    try {
      final found = await _channel.invokeMethod<String>('findDownload', {
        'folder': folder,
        'displayName': displayName,
      });
      if (found == null || found.isEmpty) return null;
      return PublishedDownload(uri: Uri.parse(found), displayName: displayName);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> deletePublished(Uri uri, {String? owner}) async {
    try {
      final deleted = await _channel.invokeMethod<bool>('deleteDownload', {
        'uri': uri.toString(),
        'owner': owner,
      });
      return deleted ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
