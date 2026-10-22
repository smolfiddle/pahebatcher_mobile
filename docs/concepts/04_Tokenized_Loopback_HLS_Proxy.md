# Spec: Tokenized Loopback HLS Proxy for External Players

**ID:** CONCEPT-004
**Date:** 2026-10-22
**Novelty:** Good integration, not invention
**Status:** Production-proven (PaheBatcher Mobile, mpv + VLC tested)

---

## 1. Problem

Android intents cannot carry HTTP headers. External video players (mpv, VLC)
connect directly to media URLs — they cannot send custom Referer, User-Agent,
or Cookie headers required by AnimePahe/Kwik CDNs. Result: player gets 403
or stalls.

## 2. Solution

Start a **loopback HTTP proxy** on `127.0.0.1`. The proxy:
1. Fetches upstream media through the app's HTTP stack (with correct headers)
2. Rewrites all playlist URIs to `127.0.0.1`
3. Hands the local URL to the external player
4. The player connects to localhost; proxy forwards to upstream

**Tokenized URLs** prevent other local apps from hijacking the stream.

## 3. Architecture

```
┌─────────────┐     ┌──────────────────┐     ┌──────────────┐
│ External     │────▶│ Loopback Proxy   │────▶│ Upstream CDN │
│ Player (mpv) │     │ 127.0.0.1:PORT   │     │ (Kwik/CDN)   │
└─────────────┘     │                  │     └──────────────┘
                    │ /token/0.m3u8    │
                    │ /token/1.ts      │
                    │ /token/2.ts      │
                    │                  │
                    │ + WebView fetch  │
                    │ + Correct headers│
                    └──────────────────┘
```

## 4. Implementation

### 4.1 Server Startup

```dart
class HlsProxyServer {
  final Map<String, _Route> _byPath = {};
  final Map<String, String> _byUpstream = {};
  String _token = '';
  int _nextId = 0;

  Future<Uri> start(StreamInfo stream) async {
    _token = _generateToken();  // 128-bit random hex
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final rootPath = _register(stream.m3u8Url, extension: '.m3u8');
    final body = await _loadPlaylist(stream.m3u8Url);
    _playlists[rootPath] = body;
    return Uri.parse('http://127.0.0.1:${server.port}$rootPath');
  }
}
```

### 4.2 Playlist Rewriting

```dart
List<int> _rewrite(String text, Uri base) {
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].startsWith('#')) {
      // Rewrite URI="..." attributes
      if (lines[i].contains('URI="')) {
        lines[i] = lines[i].replaceAllMapped(_uriAttr, (match) {
          final resolved = base.resolve(match.group(1)!);
          return 'URI="${_localUrl(_registerUri(resolved))}"';
        });
      }
    } else {
      // Rewrite segment paths
      lines[i] = _localUrl(_registerUri(base.resolve(lines[i])));
    }
  }
  return utf8.encode(lines.join('\n'));
}
```

### 4.3 Request Handling

```dart
void _handle(HttpRequest request) async {
  final route = _byPath[request.uri.path];
  if (route == null) {
    request.response.statusCode = 404;
    await request.response.close();
    return;
  }

  if (route.playlist) {
    final body = _playlists[request.uri.path] ?? await _loadPlaylist(route.upstream);
    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
      ..add(body);
  } else {
    final bytes = await _fetch(route.upstream, _headers);
    _writeBytes(request, request.response, bytes, route.contentType);
  }
  await request.response.close();
}
```

### 4.4 Range Request Support

```dart
void _writeBytes(HttpRequest req, HttpResponse res, Uint8List bytes, ContentType type) {
  final range = _parseRange(req.headers.value('range'), bytes);
  if (range != null) {
    final slice = bytes.sublist(range.start, range.end + 1);
    res
      ..statusCode = 206
      ..headers.contentLength = slice.length
      ..headers.set('content-range', 'bytes ${range.start}-${range.end}/${bytes.length}')
      ..add(slice);
  } else {
    res
      ..statusCode = 200
      ..headers.contentLength = bytes.length
      ..add(bytes);
  }
}
```

### 4.5 Token Generation

```dart
static String _generateToken() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
```

**128-bit random token** in every path. Other local apps cannot guess URLs.

### 4.6 Auto-Expiry

| Condition | Action |
| :--- | :--- |
| 30 minutes without requests | Stop proxy |
| 4 hours total lifetime | Stop proxy |
| New stream started | Stop old proxy |
| App teardown | Stop proxy |
| Keep-alive service stopped | Stop proxy |

## 5. Security Considerations

| Threat | Mitigation |
| :--- | :--- |
| Local app hijacks stream | 128-bit random token in path |
| Token guessing | 2^128 possible tokens |
| Stale proxy access | Auto-expiry (30min idle / 4hr total) |
| Port scanning | Bind to 127.0.0.1 only |
| Header leakage | Proxy injects headers; player never sees them |

## 6. Use Cases Beyond This App

1. **Any Android app** handing media to external players with custom headers
2. **Local media servers** (Jellyfin, Plex) with authentication
3. **DRM-free streaming proxies** for educational content
4. **Network debugging tools** (inspect HLS traffic)
5. **CDN testing tools** (simulate proxy behavior)

## 7. Limitations

- Full segment fetch before range slicing (memory overhead)
- Single-threaded playlist rewriting (no streaming rewrite)
- No HTTP/2 support (HTTP/1.1 only)
- Localhost only (not network-accessible)
- Token visible in player URL (mitigated by short lifetime)

## 8. References

- HLS spec (RFC 8216): https://tools.ietf.org/html/rfc8216
- Android Intent limitations: https://developer.android.com/guide/components/intents-filters
- PaheBatcher implementation: `lib/services/hls_proxy.dart`
