import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../repositories/cloudflare_repository.dart';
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
  final Map<String, ({Completer<Response<String>> completer, Uri uri})> _pending =
      {};
  int _nextId = 0;
  Future<void> _tail = Future<void>.value();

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

  Future<Response<String>> _fetch(
    Uri uri, {
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    final controller = await _ensureWebView();
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelled(uri);
    }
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
        debugPrint('WebViewFetch ${uri.host}${uri.path} status=${response.statusCode}');
      }
      return response;
    } on TimeoutException catch (error) {
      _pending.remove(id);
      await _reset();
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
    if (controller != null && desiredUserAgent == _activeUserAgent) {
      return controller;
    }
    if (controller != null) {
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
        userAgent: userAgent,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        controller.addJavaScriptHandler(
          handlerName: _handlerName,
          callback: _handleResult,
        );
      },
      onLoadStop: (controller, url) {
        if (!ready.isCompleted) ready.complete();
      },
      onReceivedError: (controller, request, error) {
        if ((request.isForMainFrame ?? false) && !ready.isCompleted) {
          ready.completeError(
            StateError('WebView load failed: ${error.description}'),
          );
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
    for (final pending in _pending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(_cancelled(pending.uri));
      }
    }
    _pending.clear();
    if (webView != null) {
      await webView.dispose();
    }
  }

  @override
  Future<void> dispose() => _reset();
}
