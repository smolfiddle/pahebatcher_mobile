import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Transport contract for AnimePahe site requests. [WebViewFetchTransport]
/// implements it because Cloudflare rejects Dart's TLS fingerprint even with
/// a valid clearance cookie; the plain-Dio implementation was removed as dead
/// code (P6.5 ARCH-14).
abstract class PaheTransport {
  Future<Response<String>> getText(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  });

  /// Loads [uri] as a real page and returns its HTML. Needed for hosts that
  /// reject non-browser clients but cannot be reached with a cross-origin
  /// `fetch()` (Kwik).
  Future<Response<String>> getPageHtml(
    Uri uri, {
    CancelToken? cancelToken,
  });

  /// Fetches a binary payload (HLS playlist, key or segment). Media CDNs
  /// reject Dart's TLS fingerprint even with correct headers, so the WebView
  /// transport performs these requests inside the browser engine.
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  });

  /// Fetches an image (poster) under its own origin. Posters depend on this
  /// abstraction rather than the WebView implementation (P6.5 ARCH-08).
  Future<Uint8List> getImageBytes(Uri uri, {CancelToken? cancelToken});

  Future<void> dispose();
}
