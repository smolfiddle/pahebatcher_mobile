import 'dart:async';

import '../data/repositories/animepahe_repository.dart';
import '../domain/models/anime.dart';
import '../domain/models/stream_info.dart';
import 'hls_proxy.dart';

/// One active external-player stream. Owns the proxy lifecycle, the
/// re-resolve callback (CDN tokens expire mid-playback), and a cancellable
/// session so the UI can offer a single Stop action (2026-12-01).
class StreamSession {
  StreamSession({required this.proxy, required this.repository}) {
    // The proxy can stop itself (idle/lifetime watchdog); clear our state so
    // the in-app banner never lies about an active stream.
    proxy.onStoppedCallback = () async => _clearState();
  }

  final HlsProxyServer proxy;
  final AnimePaheRepository repository;

  Uri? _localUri;
  StreamInfo? _stream;

  final _state = StreamController<StreamInfo?>.broadcast();
  Future<void> _opLock = Future<void>.value();

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final result = _opLock.then((_) => action());
    _opLock = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Emits the active stream, or null when no stream is running.
  Stream<StreamInfo?> watch() => _state.stream;

  StreamInfo? get current => _stream;
  Uri? get localUri => _localUri;
  bool get isActive => _stream != null;

  /// Starts (or replaces) the active stream. A previous stream is stopped
  /// first so only one proxy/keep-alive service is ever active.
  Future<Uri> start(AnimeRelease release, int quality, {StreamInfo? resolved}) {
    return _synchronized(() => _start(release, quality, resolved: resolved));
  }

  Future<Uri> _start(
    AnimeRelease release,
    int quality, {
    StreamInfo? resolved,
  }) async {
    await _stop();
    // A caller may already have resolved the stream (for audio selection).
    // Reuse it so a stream start costs one WebView round trip, not two.
    final stream =
        resolved ?? await repository.resolveStream(release, quality: quality);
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
  Future<void> stop() {
    return _synchronized(_stop);
  }

  Future<void> _stop() async {
    if (!isActive) return;
    try {
      await proxy.stop();
    } catch (_) {
      // Teardown failures must not strand the UI in a streaming state
      // (Stage-7 device finding, 2026-12-07).
    } finally {
      _clearState();
    }
  }

  void _clearState() {
    proxy.resolver = null;
    if (_stream == null) return;
    _stream = null;
    _localUri = null;
    _state.add(null);
  }

  Future<void> dispose() async {
    await stop();
    proxy.onStoppedCallback = null;
    await _state.close();
  }
}
