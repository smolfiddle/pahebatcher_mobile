import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/errors.dart';
import '../../services/hls_proxy.dart';
import '../../services/stream_keep_alive.dart';
import 'network_providers.dart';

/// One loopback HLS proxy for the app. It is deliberately not auto-disposed:
/// the external player keeps requesting playlists and segments after the
/// detail screen stops listening. It stops on the next stream, after the idle
/// or lifetime limit, or when the provider container is torn down.
final hlsProxyProvider = Provider<HlsProxyServer>((ref) {
  final http = ref.watch(httpClientProvider);
  const keepAlive = StreamKeepAlive();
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
  ref.onDispose(() => unawaited(proxy.stop()));
  return proxy;
});
