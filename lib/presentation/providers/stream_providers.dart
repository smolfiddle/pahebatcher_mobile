import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/errors.dart';
import '../../domain/models/stream_info.dart';
import '../../services/hls_proxy.dart';
import '../../services/stream_keep_alive.dart';
import '../../services/stream_session.dart';
import 'network_providers.dart';

/// One loopback HLS proxy for the app. It is deliberately not auto-disposed:
/// the external player keeps requesting playlists and segments after the
/// detail screen stops listening. It stops on the next stream, after the idle
/// or lifetime limit, or when the provider container is torn down.
final hlsProxyProvider = Provider<HlsProxyServer>((ref) {
  final http = ref.watch(httpClientProvider);
  final keepAlive = StreamKeepAlive();
  final proxy = HlsProxyServer(
    fetch: (uri, headers, cancelToken) async {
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
