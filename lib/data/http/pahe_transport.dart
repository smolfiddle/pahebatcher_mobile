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
  Future<void> dispose() async {}
}
