import 'package:dio/dio.dart';

/// Transport contract for AnimePahe site requests. The default transport is
/// [DioTransport]; [WebViewFetchTransport] replaces it because Cloudflare
/// rejects Dart's TLS fingerprint even with a valid clearance cookie.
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

  Future<void> dispose();
}

class DioTransport implements PaheTransport {
  DioTransport(this._dio);

  final Dio _dio;

  @override
  Future<Response<String>> getText(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) {
    return _dio.get<String>(
      uri.toString(),
      options: Options(responseType: ResponseType.plain, headers: headers),
      cancelToken: cancelToken,
    );
  }

  @override
  Future<Response<String>> getPageHtml(
    Uri uri, {
    CancelToken? cancelToken,
  }) {
    return _dio.get<String>(
      uri.toString(),
      options: Options(responseType: ResponseType.plain),
      cancelToken: cancelToken,
    );
  }

  @override
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) {
    return _dio.get<List<int>>(
      uri.toString(),
      options: Options(responseType: ResponseType.bytes, headers: headers),
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> dispose() async {}
}
