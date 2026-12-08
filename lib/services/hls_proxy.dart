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

/// An upstream HTTP error surfaced by the fetch transport. A real CDN 403 is
/// the primary signal of an expired token: the media transport converts it to
/// an exception BEFORE any body is available, so the proxy cannot rely on a
/// body heuristic (INV: never serve an error body as media).
class HlsFetchException implements Exception {
  const HlsFetchException(this.status, {this.message});
  final int status;
  final String? message;

  bool get isClientError => status >= 400 && status < 500;
  bool get isTokenExpired => status == 403 || status == 401;

  @override
  String toString() => 'HlsFetchException(status=$status, message=$message)';
}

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
    this.tokenRefreshInterval = const Duration(seconds: 40),
  }) : _fetch = fetch;

  static final RegExp _uriAttribute = RegExp(r'''URI="([^"]+)"''');
  static final Random _random = Random.secure();

  /// A single upstream request may not hold a segment slot forever. Native
  /// media fetches have their own timeout, but the proxy is the last line of
  /// defence: return 502 so the player can retry instead of buffering
  /// indefinitely.
  static const Duration _upstreamTimeout = Duration(seconds: 20);

  /// A re-resolve performs site-host WebView fetches; bound it so one slow
  /// resolve cannot stall the whole player wave past mpv's patience.
  static const Duration _resolverTimeout = Duration(seconds: 15);

  /// Base URI of a stream URL: everything before the final path segment.
  static Uri _routeBase(Uri uri) {
    final segments = uri.pathSegments.toList()..removeLast();
    return uri.replace(pathSegments: segments, query: '');
  }

  /// Cached playlists expire so a seek reload cannot replay token-bearing
  /// segment URLs forever (audit N16).
  static const Duration playlistCacheTtl = Duration(seconds: 20);

  /// CDN stream tokens live ~60 s. Refresh them BEFORE they expire so linear
  /// playback never hits a 403 at the token boundary (the reported 1:01 stop).
  /// Reactive recovery remains as a fallback for short-lived tokens.
  final Duration tokenRefreshInterval;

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
  final Map<String, DateTime> _playlistCachedAt = {};

  HttpServer? _server;
  Timer? _watchdog;
  Timer? _tokenRefreshTimer;
  CancelToken? _cancel;
  Map<String, String> _headers = const {};
  Uri? _localUri;
  String _token = '';
  DateTime? _startedAt;
  DateTime? _lastRequestAt;
  bool _keepAliveActive = false;
  int _nextId = 0;
  Future<void>? _resolving;

  /// Monotonic stream generation (swarm C2-01): bumped on every stop, so a
  /// refresh/resolve started for a previous stream can never adopt headers
  /// or routes into the next one after a stop/start race.
  int _generation = 0;

  /// The raw resolver future, tracked until it actually finishes (not just
  /// until our timeout stops waiting on it), so a timed-out resolve is
  /// never overlapped by a second one (swarm C2-03).
  Future<StreamInfo>? _resolverInFlight;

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
      final rootPath = _register(stream.m3u8Url, extension: '.m3u8');
      final loaded = await _fetchWithRecovery(rootPath, stream.m3u8Url);
      if (loaded == null) {
        throw const FormatException('Could not load HLS playlist');
      }
      final body = _rewrite(
        utf8.decode(loaded, allowMalformed: true),
        stream.m3u8Url,
      );
      _playlists[rootPath] = body;
      _playlistCachedAt[rootPath] = DateTime.now();
      final local = Uri.parse('http://127.0.0.1:${server.port}$rootPath');
      _localUri = local;
      server.listen(
        _handle,
        onError: (Object _) {
          // A failing request is answered by _handle; keep serving.
        },
      );
      _watchdog = Timer.periodic(checkInterval, (_) => _checkExpiry());
      if (resolver != null) {
        _tokenRefreshTimer = Timer.periodic(tokenRefreshInterval, (_) {
          unawaited(_proactiveRefresh());
        });
      }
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
    _generation++;
    _resolverInFlight = null;
    _watchdog?.cancel();
    _watchdog = null;
    _tokenRefreshTimer?.cancel();
    _tokenRefreshTimer = null;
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
    _playlistCachedAt.clear();
    _token = '';
    _startedAt = null;
    _lastRequestAt = null;
    _nextId = 0;
    _resolving = null;
    if (server != null) {
      // Fire-and-forget close (Stage-7/8 device finding, 2026-12-07): with
      // mpv holding keep-alive connections, server.close(force:) was
      // observed to never complete — awaiting it (even bounded) wedged
      // stop(), leaked the old server + foreground service, and the proxy
      // kept serving segments after Stop. The route maps above are already
      // cleared, so the old socket serves nothing; start() binds a fresh
      // server on a new ephemeral port regardless, and the OS reclaims the
      // old socket with the process.
      unawaited(server.close(force: true).catchError((Object _) => server));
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
    // Never log tokens/cookies — method, filename and Range only (INV-5,
    // swarm C2-09): the full path embeds the 128-bit stream token.
    debugPrint(
      'HLS proxy request $name method=${request.method} '
      'range=${request.headers.value(HttpHeaders.rangeHeader) ?? ''}',
    );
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
        // Cached playlists carry token-bearing segment URLs. Bound their age
        // so a seek reload cannot replay expired tokens indefinitely (N16).
        final cached = _playlists[request.uri.path];
        final cacheAt = _playlistCachedAt[request.uri.path];
        final freshEnough =
            cached != null &&
            cacheAt != null &&
            DateTime.now().difference(cacheAt) < playlistCacheTtl;
        List<int> body;
        if (freshEnough) {
          body = cached;
        } else {
          final loaded = await _fetchWithRecovery(
            request.uri.path,
            route.upstream,
          );
          if (loaded == null) {
            response.statusCode = HttpStatus.badGateway;
            await response.close();
            return;
          }
          body = _rewrite(
            utf8.decode(loaded, allowMalformed: true),
            route.upstream,
          );
          _playlists[request.uri.path] = body;
          _playlistCachedAt[request.uri.path] = DateTime.now();
          debugPrint('HLS proxy playlist refreshed $name ${body.length} bytes');
        }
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

      final bytes = await _fetchWithRecovery(request.uri.path, route.upstream);
      if (bytes == null) {
        // A real CDN failure that survived re-resolve. Return a body so mpv
        // sees a transport error rather than an empty 502.
        response.statusCode = HttpStatus.badGateway;
        await response.close();
        debugPrint('HLS proxy failed $name (upstream rejected after retry)');
        return;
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
      // Suffix longer than the body means the whole representation
      // (swarm C2-17): answer 206 from 0 instead of falling back to 200.
      start = suffix >= bytes.length ? 0 : bytes.length - suffix;
      end = bytes.length - 1;
    } else {
      start = int.tryParse(startText) ?? -1;
      end = endText.isEmpty ? bytes.length - 1 : int.tryParse(endText) ?? -1;
    }
    if (start < 0 || end < start || start >= bytes.length) return null;
    return (start: start, end: end.clamp(0, bytes.length - 1));
  }

  /// Best-effort body heuristic. Status is the primary signal (see
  /// [HlsFetchException]); this catches the secondary case where a CDN answers
  /// HTTP 200 with an error/HTML page. No length cutoff: empty bodies and long
  /// challenge pages are both possible.
  static bool _looksExpired(List<int> bytes) {
    if (bytes.isEmpty) return true;
    final text = String.fromCharCodes(bytes.take(1024)).toLowerCase();
    return text.contains('attention required') ||
        text.contains('access denied') ||
        text.contains('token expired') ||
        text.contains('403 forbidden') ||
        text.contains('forbidden') ||
        text.contains('<html') ||
        text.contains('<!doctype');
  }

  /// Fetches one upstream resource, recovering from an expired CDN token by
  /// re-resolving the stream and retrying. Returns null only after recovery
  /// is exhausted — the caller then answers 502 honestly instead of serving
  /// an error body as media.
  /// Per-request token linked to the stream cancel token (swarm C2-03):
  /// cancelling it aborts the underlying transport fetch instead of merely
  /// abandoning the wait while the fetch keeps its WebView slot.
  CancelToken _linkedToken() {
    final token = CancelToken();
    final parent = _cancel;
    if (parent == null) return token;
    if (parent.isCancelled) {
      token.cancel();
    } else {
      unawaited(parent.whenCancel.then((_) => token.cancel()));
    }
    return token;
  }

  Future<Uint8List?> _fetchWithRecovery(
    String localPath,
    Uri initialUpstream,
  ) async {
    final generation = _generation;
    var upstream = initialUpstream;
    for (var attempt = 0; attempt < 3; attempt++) {
      final attemptToken = _linkedToken();
      try {
        final bytes = await _fetch(
          upstream,
          _headers,
          attemptToken,
        ).timeout(_upstreamTimeout);
        if (!_looksExpired(bytes)) return bytes;
        debugPrint(
          'HLS proxy expiry body detected for ${upstream.path} '
          'len=${bytes.length}',
        );
      } on HlsFetchException catch (error) {
        if (!error.isTokenExpired) {
          debugPrint(
            'HLS proxy upstream error ${error.status} for '
            '${upstream.path}',
          );
          return null;
        }
        debugPrint(
          'HLS proxy CDN ${error.status} for ${upstream.path}; '
          're-resolving',
        );
      } on TimeoutException catch (_) {
        // Cancel the underlying fetch so it frees its transport slot
        // instead of running on behind our timeout (swarm C2-03).
        attemptToken.cancel();
        // A stall at the token boundary is treated like expiry: a re-resolve
        // may produce a working URL. Previously timeouts skipped recovery.
        debugPrint(
          'HLS proxy upstream timeout for ${upstream.path}; '
          're-resolving',
        );
      } catch (error) {
        debugPrint('HLS proxy fetch failed for ${upstream.path}: $error');
        return null;
      }
      // Expiry (403, error body or timeout): re-resolve once per wave, then
      // look up the rebound route by its STABLE local path.
      if (generation != _generation) return null;
      try {
        await _refreshStream();
      } catch (error) {
        debugPrint('HLS proxy re-resolve failed: $error');
        return null;
      }
      final rebound = _byPath[localPath];
      final next = rebound?.upstream;
      final changed = next != null && next.toString() != upstream.toString();
      if (kDebugMode) {
        debugPrint(
          'HLS proxy rebound ${localPath.split('/').last} '
          'found=${rebound != null} changed=$changed',
        );
      }
      if (!changed) return null;
      upstream = next;
    }
    return null;
  }

  /// Coalesced re-resolution: many segments can fail in one wave, but only
  /// one Kwik/AnimePahe resolve pass should run.
  Future<void> _refreshStream() async {
    final pending = _resolving;
    if (pending != null) return pending;
    final resolver = this.resolver;
    if (resolver == null) return;
    final future = _doRefresh(resolver, _generation);
    _resolving = future;
    try {
      await future;
    } finally {
      // Identity-guarded (swarm C2-01): a stale refresh finishing after a
      // stop/start must not clear the NEW stream's in-flight future.
      if (identical(_resolving, future)) {
        _resolving = null;
      }
    }
  }

  static Duration _remainingUntil(DateTime deadline, Duration cap) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining.isNegative) return Duration.zero;
    return remaining > cap ? cap : remaining;
  }

  Future<void> _doRefresh(StreamResolver resolver, int generation) async {
    // One overall deadline for the whole refresh — resolver PLUS playlist
    // scan (swarm C2-03): previously only the resolver call was bounded and
    // the sequential scan could run for minutes past the token boundary.
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    bool stale() =>
        generation != _generation ||
        _server == null ||
        (_cancel?.isCancelled ?? false);

    // Bound the resolver: it performs site-host WebView fetches that can each
    // take up to 60 s * 5 retries. An unbounded resolve stalls the whole wave.
    // A raw resolve still in flight from a timed-out attempt is awaited
    // (bounded by the same deadline), never overlapped by a second one.
    final StreamInfo fresh;
    final inFlight = _resolverInFlight;
    if (inFlight != null) {
      fresh = await inFlight.timeout(
        _remainingUntil(deadline, _resolverTimeout * 3),
      );
    } else {
      final raw = resolver();
      _resolverInFlight = raw;
      unawaited(
        raw.then(
          (_) {
            if (identical(_resolverInFlight, raw)) _resolverInFlight = null;
          },
          onError: (Object _) {
            if (identical(_resolverInFlight, raw)) _resolverInFlight = null;
          },
        ),
      );
      fresh = await raw.timeout(_remainingUntil(deadline, _resolverTimeout));
    }
    if (stale()) return;
    _headers = fresh.headers;

    // CDNs sign EACH file with its own token. Re-fetch the fresh playlists and
    // adopt their per-file URIs while keeping the STABLE local paths mpv has
    // cached. The fresh master itself is included so the root route is refreshed.
    final freshByPath = await _freshUrisByPath(
      fresh.m3u8Url,
      deadline: deadline,
      generation: generation,
    );
    if (stale()) return;
    var adopted = 0;
    final rootPath = _localUri?.path;
    final pruned = <String>[];
    for (final entry in _byPath.entries.toList()) {
      final old = entry.value.upstream;
      Uri? replacement = freshByPath[old.path];
      // Path-rotation fallback: same relative path under the fresh base,
      // preserving this file's own query when possible.
      replacement ??= _rebase(old, fresh.m3u8Url);
      if (replacement == null || replacement.toString() == old.toString()) {
        // Not refreshed by the new playlists (swarm C2-16): prune the
        // orphan route instead of accumulating stale token routes forever.
        if (!freshByPath.containsKey(old.path) && entry.key != rootPath) {
          pruned.add(entry.key);
        }
        continue;
      }
      _byPath[entry.key] = _Route(
        upstream: replacement,
        playlist: entry.value.playlist,
        contentType: entry.value.contentType,
      );
      adopted++;
    }
    for (final key in pruned) {
      _byPath.remove(key);
    }
    _byUpstream.clear();
    for (final entry in _byPath.entries) {
      _byUpstream[entry.value.upstream.toString()] = entry.key;
    }
    _playlists.clear();
    _playlistCachedAt.clear();
    debugPrint('HLS proxy re-resolved stream; $adopted fresh routes adopted');
  }

  /// Proactive refresh before the ~60 s CDN token expiry. Failures are logged
  /// and ignored: playback keeps using the current routes until reactive
  /// recovery takes over. Never overlaps with an in-flight reactive resolve.
  Future<void> _proactiveRefresh() async {
    if (_resolving != null || _server == null) return;
    try {
      await _refreshStream();
      debugPrint('HLS proxy proactive token refresh completed');
    } catch (error) {
      debugPrint('HLS proxy proactive token refresh failed: $error');
    }
  }

  /// Rebases [old] onto the fresh master's base when the CDN rotated its path.
  /// Keeps the file's own query so per-file signatures survive.
  static Uri? _rebase(Uri old, Uri freshMaster) {
    final masterDir = freshMaster.path.replaceFirst(RegExp(r'/[^/]+$'), '');
    final oldDir = _routeBase(old).path;
    final name = old.pathSegments.lastOrNull;
    if (name == null) return null;
    var relative = old.path;
    if (oldDir.isNotEmpty && old.path.startsWith('$oldDir/')) {
      relative = old.path.substring(oldDir.length + 1);
    }
    return freshMaster.replace(path: '$masterDir/$relative', query: old.query);
  }

  /// Fetches the freshly resolved master + media playlists and returns a
  /// path -> URI map. A bad playlist is skipped (partial results are kept) so
  /// one failing variant cannot abort recovery for every segment.
  Future<Map<String, Uri>> _freshUrisByPath(
    Uri master, {
    required DateTime deadline,
    required int generation,
  }) async {
    final result = <String, Uri>{master.path: master};
    final toFetch = <Uri>[master];
    final seen = <String>{};
    while (toFetch.isNotEmpty && seen.length < 16) {
      if (generation != _generation || DateTime.now().isAfter(deadline)) {
        break;
      }
      final uri = toFetch.removeAt(0);
      final key = uri.toString();
      if (!seen.add(key)) continue;
      final fetchToken = _linkedToken();
      try {
        final bytes = await _fetch(
          uri,
          _headers,
          fetchToken,
        ).timeout(_remainingUntil(deadline, _upstreamTimeout));
        if (_looksExpired(bytes)) {
          debugPrint('HLS proxy fresh playlist expiry body for ${uri.path}');
          continue;
        }
        final text = utf8.decode(bytes, allowMalformed: true);
        for (final raw in text.split('\n')) {
          final line = raw.trim();
          if (line.isEmpty) continue;
          if (line.startsWith('#')) {
            // AES key (and similar) routes live in URI="..." attributes
            // (swarm C2-04): collect them so per-file key tokens refresh
            // too, instead of expiring forever behind recovered segments.
            for (final match in _uriAttribute.allMatches(line)) {
              final resolved = uri.resolve(match.group(1)!);
              result[resolved.path] = resolved;
            }
            continue;
          }
          final resolved = uri.resolve(line);
          result[resolved.path] = resolved;
          if (line.toLowerCase().contains('.m3u8')) toFetch.add(resolved);
        }
      } on TimeoutException {
        fetchToken.cancel();
        debugPrint('HLS proxy fresh playlist skipped ${uri.path}: timeout');
      } catch (error) {
        debugPrint('HLS proxy fresh playlist skipped ${uri.path}: $error');
      }
    }
    return result;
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
