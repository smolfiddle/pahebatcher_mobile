import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/errors.dart';
import '../../domain/models/stream_info.dart';
import '../../services/hls_proxy.dart';
import '../../services/stream_keep_alive.dart';
import '../../services/stream_session.dart';
import 'network_providers.dart';

/// Recovers an HTTP status from the wrapped errors the HTTP client throws.
/// `NetworkException('HTTP 403 for ...')` is the real CDN-403 path; a raw
/// DioException is kept for completeness.
int _httpStatusOf(Object error) {
  if (error is DioException) return error.response?.statusCode ?? 0;
  if (error is NetworkException) {
    final match = RegExp(r'HTTP (\d+)').firstMatch(error.message);
    if (match != null) return int.tryParse(match.group(1)!) ?? 0;
    final cause = error.cause;
    if (cause is DioException) return cause.response?.statusCode ?? 0;
  }
  return 0;
}

/// One loopback HLS proxy for the app. It is deliberately not auto-disposed:
/// the external player keeps requesting playlists and segments after the
/// detail screen stops listening. It stops on the next stream, after the idle
/// or lifetime limit, or when the provider container is torn down.
final hlsProxyProvider = Provider<HlsProxyServer>((ref) {
  final http = ref.watch(httpClientProvider);
  final keepAlive = StreamKeepAlive();
  final proxy = HlsProxyServer(
    fetch: (uri, headers, cancelToken) async {
      try {
        final response = await http.getBytes(
          uri,
          userAgent: headers['User-Agent'],
          referer: headers['Referer'],
          cancelToken: cancelToken,
        );
        final data = response.data;
        if (data == null || data.isEmpty) {
          throw NetworkException('Empty payload from ${uri.host}');
        }
        return data is Uint8List ? data : Uint8List.fromList(data);
      } on AppException catch (error) {
        // Status-less expiry signals must still trigger proxy recovery
        // (swarm C2-07): a 200-with-empty-body token death and a media
        // challenge both mean "re-resolve", not a terminal 502.
        if (error is ChallengeRequiredException ||
            (error is NetworkException &&
                error.message.startsWith('Empty payload'))) {
          throw HlsFetchException(403, message: error.message);
        }
        // pahe_http_client converts a real CDN 403 into NetworkException
        // ('HTTP 403 for ...'), not a DioException. Recover the status so the
        // proxy can re-resolve; the media bridge throws before any body is
        // available, so status is the only reliable signal.
        final status = _httpStatusOf(error);
        if (kDebugMode) {
          debugPrint(
            'HLS fetch ${uri.host}${uri.path} '
            'appError=${error.runtimeType} status=$status',
          );
        }
        if (status >= 400) {
          throw HlsFetchException(status, message: error.message);
        }
        rethrow;
      } on DioException catch (error) {
        final status = error.response?.statusCode ?? 0;
        if (status >= 400) {
          throw HlsFetchException(status, message: error.message);
        }
        rethrow;
      }
    },
    onStarted: (stream) => keepAlive.start(stream.title ?? 'episode'),
    onStopped: keepAlive.stop,
  );
  // The notification Stop button flows through Dart so proxy, keep-alive and
  // the in-app banner (via onStoppedCallback) tear down together.
  keepAlive.listenForNotificationStop(() => unawaited(proxy.stop()));
  ref.onDispose(() => unawaited(proxy.stop()));
  return proxy;
});

/// Owns the one active external-player stream: start/stop/replace, CDN
/// re-resolve, and the state watched by the in-app stream banner.
final streamSessionProvider = Provider<StreamSession>((ref) {
  final session = StreamSession(
    proxy: ref.watch(hlsProxyProvider),
    repository: ref.watch(animePaheRepositoryProvider),
  );
  ref.onDispose(() => unawaited(session.dispose()));
  return session;
});

/// Active stream state for the in-app banner.
final activeStreamProvider = StreamProvider<StreamInfo?>((ref) {
  return ref.watch(streamSessionProvider).watch();
});
