import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../domain/models/stream_info.dart';

typedef HlsFetch =
    Future<Uint8List> Function(
      Uri uri,
      Map<String, String> headers,
      CancelToken cancelToken,
    );

/// Re-resolves a stream whose CDN token expired. The proxy keeps serving the
/// same loopback URL, so the external player does not notice the swap.
typedef StreamResolver = Future<StreamInfo> Function();

/// Serves one resolved HLS stream on loopback and proxies every request
/// upstream with the stream's headers. External players cannot receive the
/// AnimePahe/Kwik Referer or UA through an Android intent, so they connect to
/// this server instead (port of the CLI stream proxy).
///
/// Every path carries a random token so another local app cannot guess the
/// stream URL. The server stops itself after [idleTimeout] without requests or
/// [maxLifetime] in total, whichever comes first.
class HlsProxyServer {
  HlsProxyServer({
    required HlsFetch fetch,
    this.idleTimeout = const Duration(minutes: 30),
    this.maxLifetime = const Duration(hours: 4),
    this.checkInterval = const Duration(seconds: 30),
    this.onStarted,
    this.onStopped,
    this.resolver,
  }) : _fetch = fetch;

  static final RegExp _uriAttribute = RegExp(r'''URI="([^"]+)"''');
  static final Random _random = Random.secure();

  /// A single upstream request may not hold a segment slot forever. Native
  /// media fetches have their own timeout, but the proxy is the last line of
  /// defence: return 502 so the player can retry instead of buffering
  /// indefinitely.
  static const Duration _upstreamTimeout = Duration(seconds: 20);

  final HlsFetch _fetch;
  final Duration idleTimeout;
  final Duration maxLifetime;
  final Duration checkInterval;
  final Future<void> Function(StreamInfo stream)? onStarted;
  final Future<void> Function()? onStopped;
  StreamResolver? resolver;

  /// Called whenever the proxy stops, including its own idle/lifetime
  /// watchdog, so owners such as StreamSession can clear active state.
  Future<void> Function()? onStoppedCallback;
  final Map<String, _Route> _byPath = {};
  final Map<String, String> _byUpstream = {};
  final Map<String, List<int>> _playlists = {};

  HttpServer? _server;
  Timer? _watchdog;
  CancelToken? _cancel;
  Map<String, String> _headers = const {};
  Uri? _localUri;
  String _token = '';
  DateTime? _startedAt;
  DateTime? _lastRequestAt;
  bool _keepAliveActive = false;
  int _nextId = 0;
  Future<void>? _resolving;
  Uri? _currentUpstream;

  Uri? get localUri => _localUri;

  Future<Uri> start(StreamInfo stream) async {
    await stop();
    final cancel = CancelToken();
    _cancel = cancel;
    _headers = stream.headers;
    _token = _newToken();
    _startedAt = DateTime.now();
    _lastRequestAt = _startedAt;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    try {
      _currentUpstream = stream.m3u8Url;
      final rootPath = _register(stream.m3u8Url, extension: '.m3u8');
      final body = await _loadPlaylist(stream.m3u8Url, cancel);
      _playlists[rootPath] = body;
      final local = Uri.parse('http://127.0.0.1:${server.port}$rootPath');
      _localUri = local;
      server.listen(
        _handle,
        onError: (Object _) {
          // A failing request is answered by _handle; keep serving.
        },
      );
      _watchdog = Timer.periodic(checkInterval, (_) => _checkExpiry());
      final onStarted = this.onStarted;
      if (onStarted != null) {
        await onStarted(stream);
        _keepAliveActive = true;
      }
      return local;
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  Future<void> stop() async {
    _watchdog?.cancel();
    _watchdog = null;
    final keepAlive = _keepAliveActive;
    _keepAliveActive = false;
    final cancel = _cancel;
    _cancel = null;
    cancel?.cancel();
    final server = _server;
    _server = null;
    _localUri = null;
    _headers = const {};
    _byPath.clear();
    _byUpstream.clear();
    _playlists.clear();
    _token = '';
    _startedAt = null;
    _lastRequestAt = null;
    _nextId = 0;
    _currentUpstream = null;
    _resolving = null;
    if (server != null) {
      await server.close(force: true);
    }
    if (keepAlive) {
      try {
        await onStopped?.call();
      } catch (_) {
        // Cleanup must not fail a stream teardown.
      }
    }
    final ownerCallback = onStoppedCallback;
    if (ownerCallback != null) {
      try {
        await ownerCallback();
      } catch (_) {
        // State sync must never fail a teardown.
      }
    }
  }

  void _checkExpiry() {
    final started = _startedAt;
    final last = _lastRequestAt;
    if (started == null || last == null) return;
    final now = DateTime.now();
    if (now.difference(started) >= maxLifetime ||
        now.difference(last) >= idleTimeout) {
      unawaited(stop());
    }
  }

  Future<void> _handle(HttpRequest request) async {
    _lastRequestAt = DateTime.now();
    final response = request.response;
    final name = request.uri.pathSegments.isEmpty
        ? '?'
        : request.uri.pathSegments.last;
    debugPrint('HLS proxy request $name');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      final route = _byPath[request.uri.path];
      if (route == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      if (route.playlist) {
        final body =
            _playlists[request.uri.path] ??
            await _loadPlaylist(route.upstream, _cancel!);
        _playlists[request.uri.path] = body;
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          )
          ..headers.contentLength = body.length;
        if (request.method == 'GET') {
          await response.addStream(Stream.value(body));
        }
        await response.close();
        debugPrint('HLS proxy playlist $name ${body.length} bytes');
        return;
      }

      var bytes = await _fetch(
        route.upstream,
        _headers,
        _cancel!,
      ).timeout(_upstreamTimeout);
      if (_looksExpired(bytes)) {
        // CDN token expired mid-playback (the ~60 s stop after seeking).
        // Re-resolve once and retry the same local route so mpv keeps going.
        bytes = await _retryWithFreshStream(route.upstream, bytes);
      }
      await _writeBytes(request, response, bytes, route.contentType);
      await response.close();
      debugPrint('HLS proxy segment $name ${bytes.length} bytes');
    } catch (error) {
      debugPrint('HLS proxy failed $name: $error');
      response.statusCode = HttpStatus.badGateway;
      await response.close();
    }
  }

  Future<void> _writeBytes(
    HttpRequest request,
    HttpResponse response,
    Uint8List bytes,
    ContentType contentType,
  ) async {
    response.headers
      ..contentType = contentType
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');
    final range = request.method == 'GET'
        ? _parseRange(request.headers.value(HttpHeaders.rangeHeader), bytes)
        : null;
    if (range != null) {
      final slice = bytes.sublist(range.start, range.end + 1);
      response
        ..statusCode = HttpStatus.partialContent
        ..headers.contentLength = slice.length
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/${bytes.length}',
        );
      await response.addStream(Stream.value(slice));
      return;
    }
    response
      ..statusCode = HttpStatus.ok
      ..headers.contentLength = bytes.length;
    if (request.method == 'GET') {
      // addStream applies backpressure; a synchronous add() of a multi-MB
      // segment could block the whole proxy isolate while the player drained
      // its socket (another route to the "stalls at 20 s" symptom).
      await response.addStream(Stream.value(bytes));
    }
  }

  ({int start, int end})? _parseRange(String? header, List<int> bytes) {
    if (header == null || bytes.isEmpty) return null;
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (match == null) return null;
    final startText = match.group(1) ?? '';
    final endText = match.group(2) ?? '';
    int start;
    int end;
    if (startText.isEmpty) {
      final suffix = int.tryParse(endText);
      if (suffix == null) return null;
      start = bytes.length - suffix;
      end = bytes.length - 1;
    } else {
      start = int.tryParse(startText) ?? -1;
      end = endText.isEmpty ? bytes.length - 1 : int.tryParse(endText) ?? -1;
    }
    if (start < 0 || end < start || start >= bytes.length) return null;
    return (start: start, end: end.clamp(0, bytes.length - 1));
  }

  /// CDN expiry answers are short error/HTML bodies, never media bytes.
  static bool _looksExpired(List<int> bytes) {
    if (bytes.length > 4096) return false;
    final text = String.fromCharCodes(bytes.take(1024)).toLowerCase();
    return text.contains('attention required') ||
        text.contains('access denied') ||
        text.contains('token expired') ||
        text.contains('403 forbidden') ||
        text.contains('<html');
  }

  /// Re-resolves the stream (coalesced across concurrent segments) and retries
  /// the failed upstream with fresh headers and a fresh CDN URL.
  Future<Uint8List> _retryWithFreshStream(
    Uri upstream,
    Uint8List original,
  ) async {
    final resolver = this.resolver;
    if (resolver == null || _cancel == null) return original;
    await _refreshStream();
    // The route's upstream may have been rebound by _refreshStream. Use the
    // current route for this local path, otherwise keep the original URL.
    final rebound = _byPath.values
        .where((route) => route.upstream.path == upstream.path)
        .map((route) => route.upstream)
        .firstOrNull;
    final target = rebound ?? upstream;
    final retry = await _fetch(
      target,
      _headers,
      _cancel!,
    ).timeout(_upstreamTimeout);
    return retry;
  }

  /// Coalesced re-resolution: many segments can fail in one wave, but only
  /// one Kwik/AnimePahe resolve pass should run.
  Future<void> _refreshStream() async {
    final pending = _resolving;
    if (pending != null) return pending;
    final resolver = this.resolver;
    if (resolver == null) return;
    final future = _doRefresh(resolver);
    _resolving = future;
    try {
      await future;
    } finally {
      _resolving = null;
    }
  }

  Future<void> _doRefresh(StreamResolver resolver) async {
    try {
      final fresh = await resolver();
      if (_server == null || (_cancel?.isCancelled ?? false)) return;
      // Capture the OLD base before replacing the current stream URL.
      final oldBase = _routeBase(_currentUpstream);
      final newBase = fresh.m3u8Url;
      _headers = fresh.headers;
      _currentUpstream = newBase;
      for (final entry in _byPath.entries.toList()) {
        final route = entry.value;
        final rebound = _rebind(route.upstream, oldBase, newBase);
        _byPath[entry.key] = _Route(
          upstream: rebound,
          playlist: route.playlist,
          contentType: route.contentType,
        );
      }
      _byUpstream.clear();
      for (final entry in _byPath.entries) {
        _byUpstream[entry.value.upstream.toString()] = entry.key;
      }
      _playlists.clear();
      debugPrint('HLS proxy re-resolved stream; routes rebound');
    } catch (error) {
      debugPrint('HLS proxy re-resolve failed: $error');
    }
  }

  /// Base URI of a stream URL: everything before the master playlist file.
  static Uri _routeBase(Uri? stream) {
    if (stream == null) return Uri.parse('https://unknown/');
    final segments = stream.pathSegments.toList()..removeLast();
    return stream.replace(pathSegments: segments, query: '');
  }

  static Uri _rebind(Uri old, Uri oldBase, Uri newBase) {
    final relative = oldBase.path.isEmpty
        ? old.path
        : old.path.startsWith(oldBase.path)
        ? old.path.substring(oldBase.path.length)
        : old.path;
    final path = newBase.path.replaceFirst(RegExp(r'/[^/]+$'), '') + relative;
    // Media CDN tokens live in the query string. Carry the fresh master
    // playlist's token over so the retried segment/key does not 403 again.
    return newBase.replace(path: path, query: newBase.query);
  }

  Future<List<int>> _loadPlaylist(Uri upstream, CancelToken cancel) async {
    final bytes = await _fetch(
      upstream,
      _headers,
      cancel,
    ).timeout(_upstreamTimeout);
    final text = utf8.decode(bytes, allowMalformed: true);
    if (!text.contains('#EXTM3U')) {
      throw const FormatException('Not an HLS playlist');
    }
    return _rewrite(text, upstream);
  }

  List<int> _rewrite(String text, Uri base) {
    final lines = text.split('\n');
    for (var index = 0; index < lines.length; index++) {
      final raw = lines[index];
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#')) {
        if (!line.contains('URI="')) continue;
        lines[index] = raw.replaceAllMapped(_uriAttribute, (match) {
          final resolved = base.resolve(match.group(1)!);
          return 'URI="${_localUrl(_registerUri(resolved))}"';
        });
        continue;
      }
      lines[index] = _localUrl(_registerUri(base.resolve(line)));
    }
    return utf8.encode(lines.join('\n'));
  }

  String _localUrl(String path) {
    final server = _server;
    if (server == null) throw StateError('Proxy is not running');
    return 'http://127.0.0.1:${server.port}$path';
  }

  String _registerUri(Uri upstream) {
    final extension = _extensionOf(upstream);
    final local = _byUpstream[upstream.toString()];
    if (local != null) return local;
    return _register(upstream, extension: extension);
  }

  String _register(Uri upstream, {required String extension}) {
    final key = upstream.toString();
    final existing = _byUpstream[key];
    if (existing != null) return existing;
    final path = '/$_token/${_nextId++}$extension';
    _byPath[path] = _Route(
      upstream: upstream,
      playlist: extension == '.m3u8' || extension == '.m3u',
      contentType: _contentType(extension),
    );
    _byUpstream[key] = path;
    return path;
  }

  static String _newToken() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _extensionOf(Uri uri) {
    final path = uri.path.toLowerCase();
    for (final extension in const [
      '.m3u8',
      '.m3u',
      '.ts',
      '.m4s',
      '.mp4',
      '.key',
      '.aac',
      '.vtt',
    ]) {
      if (path.endsWith(extension)) return extension;
    }
    return '.bin';
  }

  static ContentType _contentType(String extension) {
    return switch (extension) {
      '.m3u8' || '.m3u' => ContentType('application', 'vnd.apple.mpegurl'),
      '.ts' => ContentType('video', 'mp2t'),
      '.m4s' || '.mp4' => ContentType('video', 'mp4'),
      '.aac' => ContentType('audio', 'aac'),
      '.vtt' => ContentType('text', 'vtt'),
      _ => ContentType.binary,
    };
  }
}

class _Route {
  const _Route({
    required this.upstream,
    required this.playlist,
    required this.contentType,
  });

  final Uri upstream;
  final bool playlist;
  final ContentType contentType;
}
