import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../repositories/cloudflare_repository.dart';
import '../../domain/errors.dart';
import 'challenge_detection.dart';
import 'pahe_transport.dart';

/// Runs site requests inside a hidden WebView via `fetch()`.
///
/// Cloudflare accepts the WebView engine (same TLS stack as the challenge
/// page) but rejects Dart's TLS fingerprint even with a valid `cf_clearance`
/// cookie. Requests are serialized because the hidden WebView is a single
/// page. Cookies are attached by the browser, so the clearance value never
/// enters JavaScript.
class WebViewFetchTransport implements PaheTransport {
  WebViewFetchTransport({
    required CloudflareRepository clearance,
    this.requestTimeout = const Duration(seconds: 60),
    this.initTimeout = const Duration(seconds: 30),
  }) : _clearance = clearance;

  static const _handlerName = 'PaheFetch';
  static const _imageHandlerName = 'PaheImage';
  static const _mediaHandlerName = 'PaheMedia';
  static const _mediaConcurrency = 8;
  static const _forbiddenHeaders = {
    'cookie',
    'user-agent',
    'referer',
    'origin',
    'host',
    'content-length',
  };

  final CloudflareRepository _clearance;
  final Duration requestTimeout;
  final Duration initTimeout;

  HeadlessInAppWebView? _webView;
  InAppWebViewController? _controller;
  Future<void>? _initFuture;
  String? _activeUserAgent;
  final Map<String, ({Completer<Response<String>> completer, Uri uri})>
  _pending = {};
  final Map<String, ({Completer<String> completer, Uri uri})> _mediaPending =
      {};
  int _nextId = 0;
  int _mediaNextId = 0;
  int _mediaInFlight = 0;
  final List<Completer<void>> _mediaWaiters = [];
  Future<void> _tail = Future<void>.value();
  Future<void> _navigationTail = Future<void>.value();
  Future<void> _initChain = Future<void>.value();
  Future<void>? _mediaPageFuture;
  String? _mediaPageTarget;
  bool _mediaPageLoading = false;
  Completer<void>? _pageLoad;
  Completer<String>? _imageCompleter;
  String? _currentPageUrl;
  String? _pageUserAgent;

  /// Site-priority state (P6.5 PERF-02): while a site request waits for the
  /// shared WebView to return to its origin, new media admissions pause and
  /// [_mediaDrain] signals the in-flight wave reaching zero.
  Completer<void>? _mediaDrain;
  bool _siteWaiting = false;
  Completer<void>? _siteTurn;

  @override
  Future<Response<String>> getText(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) {
    final task = _tail.then(
      (_) => _fetch(uri, headers: headers, cancelToken: cancelToken),
    );
    _tail = task.then((_) {}, onError: (_) {});
    return task;
  }

  /// Navigates the hidden WebView to [uri] and reads the rendered page HTML.
  /// Cross-origin `fetch()` would be CORS-blocked for hosts like Kwik, so the
  /// page is loaded under its own origin instead. The WebView returns to the
  /// site origin afterwards so later `fetch()` calls stay same-origin.
  @override
  Future<Response<String>> getPageHtml(Uri uri, {CancelToken? cancelToken}) {
    final task = _tail.then((_) => _loadPage(uri, cancelToken: cancelToken));
    _tail = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<Response<String>> _loadPage(
    Uri uri, {
    CancelToken? cancelToken,
  }) async {
    // Exclusive navigation (v1.1.1 hang fix): acquire the site turn BEFORE
    // the first await so a media request cannot slip into the gap between
    // _ensureWebView() and the drain and have its JS context torn down.
    _siteWaiting = true;
    InAppWebViewController? controller;
    try {
      controller = await _ensureWebView();
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      await _drainMediaWave();
      await _serializedNavigate(
        controller,
        uri,
        userAgent: await _browserUserAgent(controller),
        referer: kTargetUrl,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      final result = await _raceCancel(
        controller.evaluateJavascript(
          source: 'document.documentElement.outerHTML;',
        ),
        cancelToken,
        uri,
      ).timeout(requestTimeout);
      final html = result?.toString() ?? '';
      if (kDebugMode) {
        debugPrint(
          'WebViewFetch ${uri.host}${uri.path} page chars=${html.length}',
        );
      }
      if (looksLikeChallengeBody(html)) {
        try {
          await InAppWebViewController.clearAllCache(includeDiskFiles: true);
        } catch (_) {
          // Best effort: a cached block page must not survive a retry.
        }
        throw const ChallengeRequiredException('Challenge page on Kwik');
      }
      return Response<String>(
        requestOptions: RequestOptions(path: uri.toString()),
        statusCode: 200,
        data: html,
      );
    } finally {
      // End the site turn only after returning to the site origin: ending
      // it first would resume media admissions while the shared WebView is
      // still navigating (mid-wave teardown again).
      if (controller != null) await _returnToSite(controller);
      _endSiteTurn();
    }
  }

  /// Loads a binary resource (e.g. a poster image) under its own origin and
  /// returns the bytes. Cloudflare challenges image hosts such as
  /// `i.animepahe.pw` for plain HTTP clients, so the WebView engine fetches
  /// the resource and base64-encodes it back over the JS bridge.
  @override
  Future<Uint8List> getImageBytes(Uri uri, {CancelToken? cancelToken}) {
    final task = _tail.then((_) => _loadImage(uri, cancelToken: cancelToken));
    _tail = task.then((_) {}, onError: (_) {});
    return task;
  }

  /// Fetches HLS playlists, keys and segments inside the browser engine.
  /// Media CDNs reject Dart's TLS fingerprint even with correct headers, so
  /// the hidden WebView performs a cross-origin `fetch()` from the Kwik page
  /// (the CDN allows any origin) and returns base64 bytes.
  @override
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) {
    return _withMediaSlot(
      () => _loadBytes(uri, headers: headers, cancelToken: cancelToken),
    );
  }

  /// Races [future] against [token]'s cancellation so a user cancel is
  /// prompt even while a WebView evaluate/load is in flight (swarm C2-05);
  /// previously the token was only checked before/after the await, so a
  /// hung 60 s evaluate made Stop feel broken.
  Future<T> _raceCancel<T>(Future<T> future, CancelToken? token, Uri uri) {
    if (token == null) return future;
    final completer = Completer<T>();
    unawaited(
      token.whenCancel.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(_cancelled(uri));
        }
      }),
    );
    unawaited(
      future.then(
        (value) {
          if (!completer.isCompleted) completer.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!completer.isCompleted) completer.completeError(error, stack);
        },
      ),
    );
    return completer.future;
  }

  Future<T> _withMediaSlot<T>(Future<T> Function() action) async {
    while (true) {
      while (_siteWaiting) {
        // A site request is navigating the shared WebView; hold new media
        // work until its turn ends so the wave can drain (P6.5 PERF-02).
        final turn = _siteTurn ??= Completer<void>();
        await turn.future;
      }
      if (_mediaInFlight >= _mediaConcurrency) {
        final waiter = Completer<void>();
        _mediaWaiters.add(waiter);
        try {
          await waiter.future.timeout(requestTimeout);
        } on TimeoutException catch (_) {
          _mediaWaiters.remove(waiter);
          throw DioException(
            requestOptions: RequestOptions(path: ''),
            type: DioExceptionType.connectionTimeout,
            message: 'Media queue timed out',
          );
        }
        // We inherited a slot (audit N10). A site turn may have been acquired
        // while we waited; starting work now would tear down the media page
        // mid-fetch (the v1.1.0 hang class). Hand the slot back and re-check.
        if (_siteWaiting) {
          _releaseMediaSlot();
          continue;
        }
      } else {
        _mediaInFlight++;
      }
      try {
        return await action();
      } finally {
        _releaseMediaSlot();
      }
    }
  }

  /// Releases one media slot, transferring it to the next waiter or completing
  /// the drain when the wave empties. Completing AND clearing the drain (the
  /// v1.1.1 hang fix) prevents a stale completed completer from making every
  /// later drain-wait return instantly.
  void _releaseMediaSlot() {
    if (_mediaWaiters.isNotEmpty) {
      _mediaWaiters.removeAt(0).complete();
    } else {
      _mediaInFlight--;
      if (_mediaInFlight == 0) {
        final drain = _mediaDrain;
        _mediaDrain = null;
        if (drain != null && !drain.isCompleted) {
          drain.complete();
        }
      }
    }
  }

  Future<Response<List<int>>> _loadBytes(
    Uri uri, {
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    final controller = await _ensureWebView();
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelled(uri);
    }
    final refererValue = headers['Referer'] ?? headers['referer'] ?? kTargetUrl;
    final referer = Uri.tryParse(refererValue) ?? Uri.parse(kTargetUrl);
    final current = _currentPageUrl == null
        ? null
        : Uri.tryParse(_currentPageUrl!);
    if (current == null ||
        current.scheme != referer.scheme ||
        current.host != referer.host) {
      await _prepareMediaPage(controller, referer, cancelToken: cancelToken);
    }
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelled(uri);
    }
    final id = (++_mediaNextId).toString();
    final completer = Completer<String>();
    _mediaPending[id] = (completer: completer, uri: uri);
    final cancel = cancelToken;
    if (cancel != null) {
      unawaited(
        cancel.whenCancel.then((_) {
          final pending = _mediaPending.remove(id);
          if (pending != null && !pending.completer.isCompleted) {
            pending.completer.completeError(_cancelled(uri));
          }
        }),
      );
    }
    try {
      // Timeout the evaluate itself (v1.1.1 hang fix): evaluateJavascript has
      // no internal timeout, and one issued while the page is being torn
      // down never returns — parking the segment worker forever.
      await _raceCancel(
        controller.evaluateJavascript(
          source: _bytesScript(id, uri, _safeMediaHeaders(headers, uri)),
        ),
        cancelToken,
        uri,
      ).timeout(requestTimeout);
      final encoded = await completer.future.timeout(requestTimeout);
      // Errors arrive as structured DioExceptions from _handleMediaResult;
      // the previous ERROR-string branches here were unreachable (P6.5
      // ARCH-08).
      final bytes = base64Decode(encoded);
      final text = _htmlText(bytes);
      if (text != null && looksLikeChallengeBody(text)) {
        try {
          await InAppWebViewController.clearAllCache(includeDiskFiles: true);
        } catch (_) {
          // Best effort: a cached block page must not survive a retry.
        }
        throw const ChallengeRequiredException('Challenge page for media');
      }
      return Response<List<int>>(
        requestOptions: RequestOptions(path: uri.toString()),
        statusCode: 200,
        data: bytes,
      );
    } on TimeoutException catch (error) {
      throw DioException(
        requestOptions: RequestOptions(path: uri.toString()),
        error: error,
        type: DioExceptionType.connectionTimeout,
        message: 'WebView media fetch timed out',
      );
    } finally {
      _mediaPending.remove(id);
    }
  }

  Future<void> _prepareMediaPage(
    InAppWebViewController controller,
    Uri referer, {
    CancelToken? cancelToken,
  }) async {
    final target = referer.toString();
    final existing = _mediaPageFuture;
    if (_mediaPageLoading && existing != null && _mediaPageTarget == target) {
      return existing;
    }
    final userAgent = await _browserUserAgent(controller);
    final pending = _mediaPageFuture;
    if (_mediaPageLoading && pending != null && _mediaPageTarget == target) {
      return pending;
    }
    final task = _serializedNavigate(
      controller,
      referer,
      userAgent: userAgent,
      referer: kTargetUrl,
      cancelToken: cancelToken,
    );
    _mediaPageTarget = target;
    _mediaPageFuture = task;
    _mediaPageLoading = true;
    unawaited(
      task.then(
        (_) {
          if (identical(_mediaPageFuture, task)) {
            _mediaPageLoading = false;
            _mediaPageFuture = null;
            _mediaPageTarget = null;
          }
        },
        onError: (Object _) {
          if (identical(_mediaPageFuture, task)) {
            _mediaPageLoading = false;
            _mediaPageFuture = null;
            _mediaPageTarget = null;
          }
        },
      ),
    );
    return task;
  }

  static String? _htmlText(Uint8List bytes) {
    for (var index = 0; index < bytes.length && index < 16; index++) {
      final byte = bytes[index];
      if (byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09) {
        continue;
      }
      if (byte == 0x3C) {
        return utf8.decode(bytes, allowMalformed: true);
      }
      return null;
    }
    return null;
  }

  Future<Uint8List> _loadImage(Uri uri, {CancelToken? cancelToken}) async {
    // Acquire the site turn before the first await so a media request cannot
    // be admitted into the gap before the drain begins (2026-12-01 fix).
    _siteWaiting = true;
    InAppWebViewController? controller;
    final completer = Completer<String>();
    _imageCompleter = completer;
    final cancel = cancelToken;
    if (cancel != null) {
      unawaited(
        cancel.whenCancel.then((_) {
          if (!completer.isCompleted) {
            completer.completeError(_cancelled(uri));
          }
        }),
      );
    }
    // Hold a site turn across the whole image operation (P6.5 PERF-02):
    // images navigate the shared WebView just like site fetches, so the
    // in-flight media wave must drain first (v1.1.1 hang fix — this path
    // previously navigated regardless of running segment fetches).
    try {
      controller = await _ensureWebView();
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      await _drainMediaWave();
      await _serializedNavigate(
        controller,
        uri,
        userAgent: await _browserUserAgent(controller),
        referer: kTargetUrl,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      await _raceCancel(
        controller.evaluateJavascript(source: _imageScript()),
        cancelToken,
        uri,
      ).timeout(requestTimeout);
      final encoded = await completer.future.timeout(requestTimeout);
      // Errors arrive as structured DioExceptions from _handleImageResult
      // (P6.5 ARCH-08 unified the image protocol with the media protocol).
      final bytes = base64Decode(encoded);
      if (!_looksLikeImage(bytes)) {
        final text = utf8.decode(bytes, allowMalformed: true);
        if (looksLikeChallengeBody(text)) {
          throw const ChallengeRequiredException('Challenge page for image');
        }
        throw DioException(
          requestOptions: RequestOptions(path: uri.toString()),
          message: 'Response from $uri is not an image',
          type: DioExceptionType.badResponse,
        );
      }
      return bytes;
    } on TimeoutException catch (error) {
      throw DioException(
        requestOptions: RequestOptions(path: uri.toString()),
        error: error,
        type: DioExceptionType.connectionTimeout,
        message: 'WebView image load timed out',
      );
    } finally {
      _imageCompleter = null;
      if (controller != null) await _returnToSite(controller);
      _endSiteTurn();
    }
  }

  static bool _looksLikeImage(Uint8List bytes) {
    if (bytes.length < 12) return false;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
    if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E) return true;
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return true;
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// Headers the JS fetch may actually set (swarm C2-13): forbidden-for-JS
  /// headers (UA, Cookie, Referer, …) are dropped — the WebView's configured
  /// UA and the media page's origin are authoritative for those — and a UA
  /// mismatch against the active WebView UA is logged instead of silently
  /// ignored. Everything else (future header-dependent CDN calls) is passed
  /// through rather than dropped on the floor.
  Map<String, String> _safeMediaHeaders(Map<String, String> headers, Uri uri) {
    final requestedUa = headers['User-Agent'] ?? headers['user-agent'];
    final activeUa = _activeUserAgent;
    if (kDebugMode &&
        requestedUa != null &&
        activeUa != null &&
        requestedUa != activeUa) {
      debugPrint(
        'WebViewFetch media UA mismatch for ${uri.host}: '
        'requested differs from active WebView UA (browser UA wins)',
      );
    }
    return {
      for (final entry in headers.entries)
        if (!_forbiddenHeaders.contains(entry.key.toLowerCase()))
          entry.key: entry.value,
    };
  }

  String _bytesScript(String id, Uri uri, Map<String, String> headers) {
    // FileReader.readAsDataURL (P6.5 PERF-05) replaces the O(n) JS string
    // build (`binary += String.fromCharCode(...)`) + full btoa: the native
    // encoder avoids several full-size copies per multi-MB segment on both
    // heaps. Same wire protocol: (id, status, base64).
    return '''
(function() {
  var id = ${jsonEncode(id)};
  fetch(${jsonEncode(uri.toString())}, {method: 'GET', credentials: 'omit', headers: ${jsonEncode(headers)}})
    .then(function(response) {
      var status = response.status;
      return response.blob().then(function(blob) {
        return new Promise(function(resolve, reject) {
          var reader = new FileReader();
          reader.onload = function() { resolve({status: status, data: reader.result}); };
          reader.onerror = function() { reject(reader.error || new Error('read error')); };
          reader.readAsDataURL(blob);
        });
      });
    })
    .then(function(result) {
      var dataUrl = result.data || '';
      var comma = dataUrl.indexOf(',');
      var base64 = comma >= 0 ? dataUrl.substring(comma + 1) : '';
      window.flutter_inappwebview.callHandler(
        '$_mediaHandlerName', id, result.status, base64);
    })
    .catch(function(error) {
      window.flutter_inappwebview.callHandler(
        '$_mediaHandlerName', id, 0, 'ERROR:' + String(error));
    });
})();
''';
  }

  String _imageScript() {
    // Same blob/FileReader bridge as _bytesScript (P6.5 PERF-05); two-arg
    // (status, base64) protocol matching _handleImageResult.
    return '''
(function() {
  fetch(window.location.href, {credentials: 'include'})
    .then(function(response) { return response.blob(); })
    .then(function(blob) {
      return new Promise(function(resolve, reject) {
        var reader = new FileReader();
        reader.onload = function() { resolve(reader.result); };
        reader.onerror = function() { reject(reader.error || new Error('read error')); };
        reader.readAsDataURL(blob);
      });
    })
    .then(function(dataUrl) {
      var comma = dataUrl ? dataUrl.indexOf(',') : -1;
      var base64 = comma >= 0 ? dataUrl.substring(comma + 1) : '';
      window.flutter_inappwebview.callHandler(
        '$_imageHandlerName', 200, base64);
    })
    .catch(function(error) {
      window.flutter_inappwebview.callHandler(
        '$_imageHandlerName', 0, 'ERROR:' + String(error));
    });
})();
''';
  }

  Future<void> _serializedNavigate(
    InAppWebViewController controller,
    Uri uri, {
    String? userAgent,
    String? referer,
    CancelToken? cancelToken,
  }) {
    final task = _navigationTail.then(
      (_) => _navigate(
        controller,
        uri,
        userAgent: userAgent,
        referer: referer,
        cancelToken: cancelToken,
      ),
    );
    _navigationTail = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<void> _navigate(
    InAppWebViewController controller,
    Uri uri, {
    String? userAgent,
    String? referer,
    CancelToken? cancelToken,
  }) async {
    final load = Completer<void>();
    _pageLoad = load;
    final headers = <String, String>{
      'User-Agent': ?userAgent,
      'Referer': ?referer,
    };
    try {
      await controller.loadUrl(
        urlRequest: URLRequest(
          url: WebUri(uri.toString()),
          headers: headers.isEmpty ? null : headers,
        ),
      );
      await _raceCancel(load.future, cancelToken, uri).timeout(requestTimeout);
    } on TimeoutException catch (error) {
      throw DioException(
        requestOptions: RequestOptions(path: uri.toString()),
        error: error,
        type: DioExceptionType.connectionTimeout,
        message: 'WebView page load timed out',
      );
    } finally {
      _pageLoad = null;
    }
  }

  /// Kwik's WAF blocks the stock Android WebView UA (`; wv`, `Version/4.0`)
  /// while a plain Chrome UA on the same engine passes. The site keeps its
  /// default UA: `cf_clearance` is bound to the UA that solved its challenge.
  Future<String?> _browserUserAgent(InAppWebViewController controller) async {
    final cached = _pageUserAgent;
    if (cached != null) return cached;
    try {
      final raw = await controller
          .evaluateJavascript(source: 'navigator.userAgent;')
          .timeout(requestTimeout);
      final ua = raw
          ?.toString()
          .replaceAll('; wv', '')
          .replaceAll(RegExp(r'Version/[\d.]+ '), '');
      if (ua != null && ua.isNotEmpty && ua != 'null') {
        _pageUserAgent = ua;
        return ua;
      }
    } catch (_) {
      // Fall through: a null UA keeps the WebView default.
    }
    return null;
  }

  Future<void> _returnToSite(InAppWebViewController controller) async {
    // Check origin first: if already at site, skip the media wait entirely.
    final current = _currentPageUrl;
    if (current != null && current.startsWith(kTargetUrl)) return;
    // Signal-based drain (P6.5 PERF-02): the old 50ms poll never fired while
    // the media queue was saturated — slot transfer kept _mediaInFlight
    // pinned at the cap, so site requests froze behind entire download
    // waves. Pausing admissions here lets the in-flight wave finish.
    _siteWaiting = true;
    await _drainMediaWave();
    final now = _currentPageUrl;
    if (now != null && !now.startsWith(kTargetUrl)) {
      try {
        await _serializedNavigate(controller, Uri.parse(kTargetUrl));
      } catch (_) {
        // Best effort; a later site fetch retries the return.
      }
    }
  }

  /// Waits until no media fetch is in flight. A FRESH completer per wait:
  /// the v1.1.0 hang kept the first (completed) completer in [_mediaDrain],
  /// so every subsequent wait returned immediately and the caller navigated
  /// the shared WebView mid-wave, destroying the media page's JS context
  /// with segment fetches still pending (downloads froze near completion
  /// until their 60s timeouts escaped, one retry at a time).
  Future<void> _drainMediaWave() async {
    while (_mediaInFlight > 0) {
      final drain = _mediaDrain = Completer<void>();
      await drain.future;
    }
  }

  /// Releases the site turn: media admissions resume (P6.5 PERF-02).
  void _endSiteTurn() {
    if (!_siteWaiting) return;
    _siteWaiting = false;
    final turn = _siteTurn;
    _siteTurn = null;
    if (turn != null && !turn.isCompleted) turn.complete();
  }

  Future<Response<String>> _fetch(
    Uri uri, {
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    // Acquire the site turn before the first await: _returnToSite navigates
    // the shared WebView, so media admissions must be held and its wave
    // drained first (2026-12-01 amendment, same class as _loadPage/_loadImage).
    _siteWaiting = true;
    InAppWebViewController? controller;
    try {
      controller = await _ensureWebView();
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      await _returnToSite(controller);
    } catch (_) {
      _endSiteTurn();
      rethrow;
    }
    final id = (++_nextId).toString();
    final completer = Completer<Response<String>>();
    _pending[id] = (completer: completer, uri: uri);
    // Prompt cancellation (swarm C2-05): complete the pending request as
    // cancelled immediately instead of waiting out the 60 s timeout.
    final cancel = cancelToken;
    if (cancel != null) {
      unawaited(
        cancel.whenCancel.then((_) {
          final pending = _pending.remove(id);
          if (pending != null && !pending.completer.isCompleted) {
            pending.completer.completeError(_cancelled(uri));
          }
        }),
      );
    }

    final safeHeaders = Map<String, String>.from(headers)
      ..removeWhere((key, _) => _forbiddenHeaders.contains(key.toLowerCase()));

    try {
      // Timeout on the injector itself (v1.1.1 hang fix): an orphaned
      // evaluate on a navigating/destroyed page can never call back, and
      // this runs serialized on the tail — one parked evaluate would block
      // every later site fetch and image load forever.
      await _raceCancel(
        controller.evaluateJavascript(
          source: _script(id: id, uri: uri, headers: safeHeaders),
        ),
        cancelToken,
        uri,
      ).timeout(requestTimeout);
      final response = await completer.future.timeout(requestTimeout);
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      if (kDebugMode) {
        debugPrint(
          'WebViewFetch ${uri.host}${uri.path} status=${response.statusCode}',
        );
      }
      return response;
    } on TimeoutException catch (error) {
      _pending.remove(id);
      // Scoped teardown (audit N4): only this request fails. A full reset
      // would abort every in-flight media fetch as a fake user cancel.
      throw DioException(
        requestOptions: RequestOptions(path: uri.toString()),
        error: error,
        type: DioExceptionType.connectionTimeout,
        message: 'WebView fetch timed out',
      );
    } catch (_) {
      _pending.remove(id);
      rethrow;
    } finally {
      _endSiteTurn();
    }
  }

  String _script({
    required String id,
    required Uri uri,
    required Map<String, String> headers,
  }) {
    return '''
(function() {
  var id = ${jsonEncode(id)};
  var url = ${jsonEncode(uri.toString())};
  var headers = ${jsonEncode(headers)};
  fetch(url, {method: 'GET', credentials: 'include', headers: headers})
    .then(function(response) {
      return response.text().then(function(body) {
        window.flutter_inappwebview.callHandler(
          '$_handlerName', id, response.status, body);
      });
    })
    .catch(function(error) {
      window.flutter_inappwebview.callHandler(
        '$_handlerName', id, 0, 'FETCH_ERROR: ' + String(error));
    });
})();
''';
  }

  /// Serialized through [_initChain] (swarm C2-15): the UA-change reset and
  /// the init-failure reset both ran unlocked while other callers awaited
  /// the shared init future, so a reset could dispose a just-created
  /// WebView or orphan an awaiter into a 30 s stall. Every call now runs
  /// exclusively, then re-checks the controller state.
  Future<InAppWebViewController> _ensureWebView() {
    final task = _initChain.then((_) => _ensureWebViewLocked());
    _initChain = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<InAppWebViewController> _ensureWebViewLocked() async {
    final clearance = await _clearance.current();
    final desiredUserAgent = clearance?.userAgent;
    final controller = _controller;
    if (controller != null) {
      // Only reset when a concrete new UA differs from the active one
      // (audit N5). A null clearance must not tear down a working WebView.
      if (desiredUserAgent != null && desiredUserAgent == _activeUserAgent) {
        return controller;
      }
      if (desiredUserAgent == null) {
        return controller;
      }
      await _reset();
    }
    final init = _initFuture ??= _initialize(desiredUserAgent);
    await init;
    return _controller!;
  }

  Future<void> _initialize(String? userAgent) async {
    final ready = Completer<void>();
    final webView = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(kTargetUrl)),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        domStorageEnabled: true,
        useHybridComposition: true,
        allowFileAccess: false,
        allowContentAccess: false,
        cacheMode: CacheMode.LOAD_NO_CACHE,
        userAgent: userAgent,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        controller.addJavaScriptHandler(
          handlerName: _handlerName,
          callback: _handleResult,
        );
        controller.addJavaScriptHandler(
          handlerName: _imageHandlerName,
          callback: _handleImageResult,
        );
        controller.addJavaScriptHandler(
          handlerName: _mediaHandlerName,
          callback: _handleMediaResult,
        );
      },
      onLoadStop: (controller, url) {
        _currentPageUrl = url?.toString() ?? _currentPageUrl;
        final load = _pageLoad;
        if (load != null && !load.isCompleted) {
          load.complete();
        }
        if (!ready.isCompleted) ready.complete();
      },
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame ?? false) {
          final load = _pageLoad;
          if (load != null && !load.isCompleted) {
            load.completeError(
              StateError('WebView load failed: ${error.description}'),
            );
          }
          if (!ready.isCompleted) {
            ready.completeError(
              StateError('WebView load failed: ${error.description}'),
            );
          }
        }
      },
    );
    _webView = webView;
    _activeUserAgent = userAgent;
    try {
      await webView.run();
      await ready.future.timeout(initTimeout);
      if (kDebugMode) {
        debugPrint('WebViewFetch ready ua=${userAgent ?? "default"}');
      }
    } catch (error) {
      _initFuture = null;
      await _reset();
      throw DioException(
        requestOptions: RequestOptions(path: kTargetUrl),
        error: error,
        type: DioExceptionType.connectionError,
        message: 'WebView transport failed to start',
      );
    }
  }

  void _handleImageResult(List<dynamic> args) {
    // Structured status handling, unified with _handleMediaResult (P6.5
    // ARCH-08). The legacy single-arg payload form is still accepted.
    final completer = _imageCompleter;
    if (completer == null || completer.isCompleted) return;
    final status = args.isNotEmpty
        ? (args[0] is int ? args[0] as int : int.tryParse('${args[0]}') ?? 0)
        : 200;
    final payload = args.length >= 2
        ? (args[1]?.toString() ?? '')
        : (args.isEmpty ? '' : '${args[0]}');
    final requestOptions = RequestOptions(path: kTargetUrl);
    if (status == 0) {
      completer.completeError(
        DioException(
          requestOptions: requestOptions,
          error: payload,
          type: DioExceptionType.connectionError,
        ),
      );
      return;
    }
    if (status >= 400) {
      completer.completeError(
        DioException(
          requestOptions: requestOptions,
          response: Response<List<int>>(
            requestOptions: requestOptions,
            statusCode: status,
          ),
          type: DioExceptionType.badResponse,
        ),
      );
      return;
    }
    completer.complete(payload);
  }

  void _handleMediaResult(List<dynamic> args) {
    if (args.length < 3) return;
    final id = args[0]?.toString();
    if (id == null) return;
    final pending = _mediaPending.remove(id);
    if (pending == null || pending.completer.isCompleted) return;

    final status = args[1] is int
        ? args[1] as int
        : int.tryParse('${args[1]}') ?? 0;
    final payload = args[2]?.toString() ?? '';
    final requestOptions = RequestOptions(path: pending.uri.toString());
    if (status == 0) {
      pending.completer.completeError(
        DioException(
          requestOptions: requestOptions,
          error: payload,
          type: DioExceptionType.connectionError,
        ),
      );
      return;
    }
    if (status >= 400) {
      pending.completer.completeError(
        DioException(
          requestOptions: requestOptions,
          response: Response<List<int>>(
            requestOptions: requestOptions,
            statusCode: status,
          ),
          type: DioExceptionType.badResponse,
        ),
      );
      return;
    }
    pending.completer.complete(payload);
  }

  void _handleResult(List<dynamic> args) {
    if (args.length < 3) return;
    final id = args[0]?.toString();
    final pending = _pending.remove(id);
    if (pending == null || pending.completer.isCompleted) return;

    final status = args[1] is int
        ? args[1] as int
        : int.tryParse('${args[1]}') ?? 0;
    final body = args[2]?.toString() ?? '';
    final requestOptions = RequestOptions(path: pending.uri.toString());

    if (status == 0) {
      pending.completer.completeError(
        DioException(
          requestOptions: requestOptions,
          error: body,
          type: DioExceptionType.connectionError,
        ),
      );
      return;
    }
    final response = Response<String>(
      requestOptions: requestOptions,
      statusCode: status,
      data: body,
    );
    if (status >= 400) {
      pending.completer.completeError(
        DioException(
          requestOptions: requestOptions,
          response: response,
          type: DioExceptionType.badResponse,
        ),
      );
      return;
    }
    pending.completer.complete(response);
  }

  DioException _cancelled(Uri uri) {
    return DioException(
      requestOptions: RequestOptions(path: uri.toString()),
      type: DioExceptionType.cancel,
    );
  }

  Future<void> _reset() async {
    final webView = _webView;
    _webView = null;
    _controller = null;
    _initFuture = null;
    _activeUserAgent = null;
    _pageUserAgent = null;
    _currentPageUrl = null;
    for (final pending in _pending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(_cancelled(pending.uri));
      }
    }
    _pending.clear();
    for (final pending in _mediaPending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(_cancelled(pending.uri));
      }
    }
    _mediaPending.clear();
    _mediaPageFuture = null;
    _mediaPageTarget = null;
    _mediaPageLoading = false;
    _siteWaiting = false;
    final turn = _siteTurn;
    _siteTurn = null;
    if (turn != null && !turn.isCompleted) turn.complete();
    // Flush the media queue too (swarm C2-02): waiters parked with no
    // timeout and drain-waiters on _mediaDrain previously hung forever
    // after a UA-change reset, wedging every later media fetch.
    for (final waiter in _mediaWaiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _mediaWaiters.clear();
    _mediaInFlight = 0;
    final drain = _mediaDrain;
    _mediaDrain = null;
    if (drain != null && !drain.isCompleted) drain.complete();
    final image = _imageCompleter;
    if (image != null && !image.isCompleted) {
      image.completeError(_cancelled(Uri.parse(kTargetUrl)));
    }
    if (webView != null) {
      await webView.dispose();
    }
  }

  @override
  Future<void> dispose() => _reset();
}
