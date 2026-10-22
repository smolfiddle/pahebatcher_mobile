# Spec: WebView TLS Fingerprint Bypass

**ID:** CONCEPT-001
**Date:** 2026-10-22
**Novelty:** First known Flutter/Dart solution to TLS fingerprint-based blocking
**Status:** Production-proven (PaheBatcher Mobile, device-tested TECNO KL6)

---

## 1. Problem

Cloudflare, Akamai, and other CDNs use TLS fingerprinting (JA3/JA4) to
block non-browser HTTP clients. Even with valid `cf_clearance` cookies and
matching User-Agent strings, Dart's `dio`/`HttpClient` is rejected with
HTTP 403.

**Root cause:** Dart's TLS stack produces a distinct JA3 fingerprint that
differs from Chrome/Firefox/Safari. The CDN sees a valid cookie but an
"impossible" TLS fingerprint combination.

**Device evidence (2026-10-19):**
```
Dart/dio request:  HTTP 403 (valid cf_clearance + matching UA)
WebView/Chrome:    HTTP 200 (same device, same network, same cookies)
```

## 2. Solution

Route all CDN-blocked requests through a **hidden WebView's `fetch()`**.
The WebView's TLS stack IS a real browser engine — its JA3 fingerprint
matches Chrome exactly. The CDN cannot distinguish it from a real browser.

### Architecture

```
┌─────────────────────────────────────────────────┐
│                  Flutter App                     │
│                                                  │
│  ┌──────────────┐      ┌──────────────────────┐ │
│  │  dio (HTTP)  │      │ WebViewFetchTransport│ │
│  │              │      │ (hidden WebView)     │ │
│  │ Non-CDN hosts│      │                      │ │
│  │ (Kwik, etc)  │      │ • fetch() via JS     │ │
│  └──────────────┘      │ • base64 for bytes   │ │
│                        │ • cookie jar shared  │ │
│                        └──────────┬───────────┘ │
│                                   │             │
└───────────────────────────────────┼─────────────┘
                                    │
                            ┌───────▼───────┐
                            │ Android WebView│
                            │ (Chrome TLS)   │
                            │ JA3 = Chrome   │
                            └───────────────┘
```

## 3. Implementation

### 3.1 WebView Initialization

```dart
final webView = HeadlessInAppWebView(
  initialUrlRequest: URLRequest(url: WebUri('https://target-site.com/')),
  initialSettings: InAppWebViewSettings(
    javaScriptEnabled: true,
    domStorageEnabled: true,
    useHybridComposition: true,
    allowFileAccess: false,
    allowContentAccess: false,
    cacheMode: CacheMode.LOAD_NO_CACHE,
    userAgent: capturedUserAgent,
  ),
);
```

### 3.2 JS Bridge for Fetch

```dart
// Inject JavaScript to fetch and return base64
String fetchScript(String id, Uri uri, Map<String, String> headers) {
  return '''
  (function() {
    var id = ${jsonEncode(id)};
    fetch(${jsonEncode(uri.toString())}, {
      method: 'GET',
      credentials: 'include',
      headers: ${jsonEncode(headers)}
    })
    .then(function(response) {
      return response.arrayBuffer().then(function(buffer) {
        var bytes = new Uint8Array(buffer);
        var binary = '';
        for (var i = 0; i < bytes.length; i += 8192) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
        }
        window.flutter_inappwebview.callHandler(
          'MediaHandler', id, response.status,
          bytes.length ? btoa(binary) : '');
      });
    })
    .catch(function(error) {
      window.flutter_inappwebview.callHandler(
        'MediaHandler', id, 0, 'ERROR:' + String(error));
    });
  })();
  ''';
}
```

### 3.3 Response Handling

```dart
void handleMediaResult(List<dynamic> args) {
  final id = args[0]?.toString();
  final status = args[1] is int ? args[1] as int : 0;
  final payload = args[2]?.toString() ?? '';

  if (status == 0) {
    // Network error
    pending[id]?.completeError(DioException(...));
    return;
  }
  if (status >= 400) {
    // HTTP error
    pending[id]?.completeError(DioException(...));
    return;
  }
  // Success: decode base64
  pending[id]?.complete(base64Decode(payload));
}
```

### 3.4 Cookie Sharing

The WebView's native `CookieManager` shares cookies with the system. After
solving a Cloudflare challenge in the visible WebView, the `cf_clearance`
cookie is automatically available to the hidden WebView's `fetch()` calls.

**Critical:** Never log `cf_clearance` values. Store only presence and
cookie names.

## 4. Concurrency Model

```
_mediaConcurrency = 8  // Max concurrent media fetches

_withMediaSlot(action):
  if inFlight >= max: wait for slot
  take slot (transfer ownership on wake)
  try: await action()
  finally: release slot (transfer to next waiter)
```

**Slot ownership transfer** prevents new arrivals from stealing freed slots
(a race condition found in audit).

## 5. Edge Cases

| Case | Handling |
| :--- | :--- |
| Origin mismatch | Navigate to referer page before fetch |
| Challenge page response | Detect markers, throw `ChallengeRequiredException` |
| Timeout | Scoped teardown (fail only this request, not all) |
| Cookie loss | Keep WebView alive (don't reset on null clearance) |
| Concurrent navigation | Serialize site fetches; media fetches use origin check |

## 6. Use Cases Beyond This App

1. **Any Flutter/Dart app** accessing Cloudflare/Akamai-protected APIs
2. **Web scraping apps** needing browser-grade TLS without Puppeteer
3. **Android apps** accessing TLS-fingerprinted CDNs (video, gaming, analytics)
4. **Testing tools** that need to simulate browser TLS from a mobile device

## 7. Limitations

- Adds a hidden WebView instance (~10-30MB memory)
- JS bridge adds latency (~5-15ms per request)
- Base64 encoding adds ~33% overhead for binary payloads
- WebView navigation is serialized (no concurrent page loads)
- Requires `flutter_inappwebview` package

## 8. References

- `curl_cffi` (Python TLS impersonation): https://github.com/lexiforest/curl_cffi
- JA3 fingerprinting: https://github.com/salesforce/ja3
- Cloudflare TLS fingerprinting: https://blog.cloudflare.com/tls-fingerprinting/
- PaheBatcher implementation: `lib/data/http/webview_fetch_transport.dart`
