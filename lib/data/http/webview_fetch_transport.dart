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
  Future<void>? _mediaPageFuture;
  String? _mediaPageTarget;
  bool _mediaPageLoading = false;
  Completer<void>? _pageLoad;
  Completer<String>? _imageCompleter;
  String? _currentPageUrl;
  String? _pageUserAgent;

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
    final controller = await _ensureWebView();
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelled(uri);
    }
    try {
      await _serializedNavigate(
        controller,
        uri,
        userAgent: await _browserUserAgent(controller),
        referer: kTargetUrl,
      );
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      final result = await controller.evaluateJavascript(
        source: 'document.documentElement.outerHTML;',
      );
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
      await _returnToSite(controller);
    }
  }

  /// Loads a binary resource (e.g. a poster image) under its own origin and
  /// returns the bytes. Cloudflare challenges image hosts such as
  /// `i.animepahe.pw` for plain HTTP clients, so the WebView engine fetches
  /// the resource and base64-encodes it back over the JS bridge.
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

  Future<T> _withMediaSlot<T>(Future<T> Function() action) async {
    if (_mediaInFlight >= _mediaConcurrency) {
      final waiter = Completer<void>();
      _mediaWaiters.add(waiter);
      await waiter.future;
      // Slot transferred from the previous occupant (audit N10); do not
      // increment again or a new arrival can steal the freed slot.
    } else {
      _mediaInFlight++;
    }
    try {
      return await action();
    } finally {
      if (_mediaWaiters.isNotEmpty) {
        _mediaWaiters.removeAt(0).complete();
        // Slot ownership transfers to the woken waiter.
      } else {
        _mediaInFlight--;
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
      await _prepareMediaPage(controller, referer);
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
      await controller.evaluateJavascript(source: _bytesScript(id, uri));
      final encoded = await completer.future.timeout(requestTimeout);
      if (encoded.startsWith('ERROR: HTTP ')) {
        final status = int.tryParse(encoded.substring('ERROR: HTTP '.length));
        throw DioException(
          requestOptions: RequestOptions(path: uri.toString()),
          response: Response<List<int>>(
            requestOptions: RequestOptions(path: uri.toString()),
            statusCode: status,
          ),
          type: DioExceptionType.badResponse,
        );
      }
      if (encoded.startsWith('ERROR:')) {
        throw DioException(
          requestOptions: RequestOptions(path: uri.toString()),
          error: encoded,
          type: DioExceptionType.connectionError,
        );
      }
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
    Uri referer,
  ) async {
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
    final controller = await _ensureWebView();
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelled(uri);
    }
    final completer = Completer<String>();
    _imageCompleter = completer;
    try {
      await _serializedNavigate(
        controller,
        uri,
        userAgent: await _browserUserAgent(controller),
        referer: kTargetUrl,
      );
      if (cancelToken?.isCancelled ?? false) {
        throw _cancelled(uri);
      }
      await controller.evaluateJavascript(source: _imageScript());
      final encoded = await completer.future.timeout(requestTimeout);
      if (encoded.startsWith('ERROR:')) {
        throw DioException(
          requestOptions: RequestOptions(path: uri.toString()),
          error: encoded,
          type: DioExceptionType.connectionError,
        );
      }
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
      await _returnToSite(controller);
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

  String _bytesScript(String id, Uri uri) {
    return '''
(function() {
  var id = ${jsonEncode(id)};
  fetch(${jsonEncode(uri.toString())}, {method: 'GET', credentials: 'omit'})
    .then(function(response) {
      return response.arrayBuffer().then(function(buffer) {
        var bytes = new Uint8Array(buffer);
        var binary = '';
        for (var i = 0; i < bytes.length; i += 8192) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
        }
        window.flutter_inappwebview.callHandler(
          '$_mediaHandlerName', id, response.status,
          bytes.length ? btoa(binary) : '');
      });
    })
    .catch(function(error) {
      window.flutter_inappwebview.callHandler(
        '$_mediaHandlerName', id, 0, 'ERROR:' + String(error));
    });
})();
''';
  }

  String _imageScript() {
    return '''
(function() {
  fetch(window.location.href, {credentials: 'include'})
    .then(function(response) { return response.arrayBuffer(); })
    .then(function(buffer) {
      var bytes = new Uint8Array(buffer);
      var binary = '';
      for (var i = 0; i < bytes.length; i += 8192) {
        binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
      }
      window.flutter_inappwebview.callHandler(
        '$_imageHandlerName', bytes.length ? btoa(binary) : '');
    })
    .catch(function(error) {
      window.flutter_inappwebview.callHandler(
        '$_imageHandlerName', 'ERROR:' + String(error));
    });
})();
''';
  }

  Future<void> _serializedNavigate(
    InAppWebViewController controller,
    Uri uri, {
    String? userAgent,
    String? referer,
  }) {
    final task = _navigationTail.then(
      (_) => _navigate(controller, uri, userAgent: userAgent, referer: referer),
    );
    _navigationTail = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<void> _navigate(
    InAppWebViewController controller,
    Uri uri, {
    String? userAgent,
    String? referer,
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
      await load.future.timeout(requestTimeout);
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
      final raw = await controller.evaluateJavascript(
        source: 'navigator.userAgent;',
      );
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
    // Wait for in-flight media fetches before navigating away (audit N3).
    while (_mediaInFlight > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final now = _currentPageUrl;
    if (now != null && !now.startsWith(kTargetUrl)) {
      try {
        await _serializedNavigate(controller, Uri.parse(kTargetUrl));
      } catch (_) {
        // Best effort; a later site fetch retries the return.
      }
    }
  }

  Future<Response<String>> _fetch(
    Uri uri, {
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    final controller = await _ensureWebView();
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelled(uri);
    }
    await _returnToSite(controller);
    final id = (++_nextId).toString();
    final completer = Completer<Response<String>>();
    _pending[id] = (completer: completer, uri: uri);

    final safeHeaders = Map<String, String>.from(headers)
      ..removeWhere((key, _) => _forbiddenHeaders.contains(key.toLowerCase()));

    try {
      await controller.evaluateJavascript(
        source: _script(id: id, uri: uri, headers: safeHeaders),
      );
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

  Future<InAppWebViewController> _ensureWebView() async {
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
    final completer = _imageCompleter;
    if (completer == null || completer.isCompleted) return;
    final payload = args.length >= 2
        ? args[1]
        : (args.isEmpty ? null : args[0]);
    final status = args.length >= 2
        ? (args[0] is int ? args[0] as int : int.tryParse('${args[0]}') ?? 0)
        : 200;
    if (status != 0 && status != 200) {
      completer.complete('ERROR: HTTP $status');
      return;
    }
    completer.complete(payload?.toString() ?? '');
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
