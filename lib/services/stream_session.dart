import 'dart:async';

import '../data/repositories/animepahe_repository.dart';
import '../domain/models/anime.dart';
import '../domain/models/stream_info.dart';
import 'hls_proxy.dart';

/// One active external-player stream. Owns the proxy lifecycle, the
/// re-resolve callback (CDN tokens expire mid-playback), and a cancellable
/// session so the UI can offer a single Stop action (2026-12-01).
class StreamSession {
  StreamSession({
    required this.proxy,
    required this.repository,
  });

  final HlsProxyServer proxy;
  final AnimePaheRepository repository;

  Uri? _localUri;
  StreamInfo? _stream;

  final _state = StreamController<StreamInfo?>.broadcast();

  /// Emits the active stream, or null when no stream is running.
  Stream<StreamInfo?> watch() => _state.stream;

  StreamInfo? get current => _stream;
  Uri? get localUri => _localUri;
  bool get isActive => _stream != null;

  /// Starts (or replaces) the active stream. A previous stream is stopped
  /// first so only one proxy/keep-alive service is ever active.
  Future<Uri> start(AnimeRelease release, int quality) async {
    await stop();
    final stream = await repository.resolveStream(release, quality: quality);
    _stream = stream;
    // The proxy calls this on CDN expiry; it must resolve the SAME release
    // and quality so the external player keeps playing the same episode.
    proxy.resolver = () => repository.resolveStream(
          release.copyWith(audio: stream.audio),
          quality: quality,
        );
    try {
      final local = await proxy.start(stream);
      _localUri = local;
      _state.add(stream);
      return local;
    } catch (_) {
      _stream = null;
      _localUri = null;
      proxy.resolver = null;
      _state.add(null);
      rethrow;
    }
  }

  /// Stops the active stream and releases the proxy/keep-alive service.
  Future<void> stop() async {
    if (!isActive) return;
    await proxy.stop();
    proxy.resolver = null;
    _stream = null;
    _localUri = null;
    _state.add(null);
  }

  Future<void> dispose() async {
    await stop();
    await _state.close();
  }
}
