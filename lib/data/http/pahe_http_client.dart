import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../domain/errors.dart';
import '../../domain/hosts.dart';
import '../repositories/cloudflare_repository.dart';
import 'challenge_detection.dart';
import 'pahe_transport.dart';

export 'challenge_detection.dart' show kDefaultUserAgent, kTargetUrl;

class RetryPolicy {
  const RetryPolicy({
    this.attempts = 5,
    this.baseDelay = const Duration(seconds: 1),
    this.maxDelay = const Duration(seconds: 30),
    this.jitter = 0.2,
    this.overallTimeout = const Duration(minutes: 3),
  });

  final int attempts;
  final Duration baseDelay;
  final Duration maxDelay;
  final double jitter;

  /// Overall wall-clock budget for one logical request across all attempts
  /// (swarm C2-14): without it, 5 attempts × 60 s transport timeouts plus
  /// backoff — serialized on the single WebView tail and multiplied by host
  /// probing — could freeze the app for many minutes with no bound.
  final Duration overallTimeout;

  Duration delayForAttempt(int attempt, Random random) {
    final exponential = baseDelay * pow(2, attempt - 1);
    final capped = exponential > maxDelay ? maxDelay : exponential;
    final factor = 1 + (random.nextDouble() * 2 - 1) * jitter;
    return Duration(milliseconds: (capped.inMilliseconds * factor).round());
  }
}

class PaheHttpClient {
  PaheHttpClient({
    required CloudflareRepository clearance,
    Dio? dio,
    PaheTransport? siteTransport,
    this.retry = const RetryPolicy(),
    Random? random,
    Future<void> Function(Duration)? sleep,
  }) : _clearance = clearance,
       // The Dio fallback (hosts the WebView patterns miss) previously had
       // NO timeouts at all — one such host could hang forever (C2-06).
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 15),
               sendTimeout: const Duration(seconds: 60),
               receiveTimeout: const Duration(seconds: 60),
             ),
           ),
       _siteTransport = siteTransport,
       _random = random ?? Random(),
       _sleep = sleep ?? Future<void>.delayed;

  final CloudflareRepository _clearance;
  final Dio _dio;
  final PaheTransport? _siteTransport;
  final RetryPolicy retry;
  final Random _random;
  final Future<void> Function(Duration) _sleep;

  bool _isSiteHost(String host) => siteHostPattern.hasMatch(host);

  bool _isKwikHost(String host) => kwikHostPattern.hasMatch(host);

  Future<Map<String, String>> _headers({
    required bool attachClearance,
    Uri? uri,
  }) async {
    if (!attachClearance) {
      return {'User-Agent': kDefaultUserAgent};
    }
    final clearance = await _clearance.current();
    return {
      'User-Agent': clearance?.userAgent ?? kDefaultUserAgent,
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'en-US,en;q=0.9',
      'Referer': 'https://animepahe.pw/',
      'Origin': 'https://animepahe.pw',
      'sec-ch-ua':
          '"Chromium";v="134", "Not:A-Brand";v="24", "Google Chrome";v="134"',
      'sec-ch-ua-mobile': '?1',
      'sec-ch-ua-platform': '"Android"',
      'Sec-Fetch-Dest': 'empty',
      'Sec-Fetch-Mode': 'cors',
      'Sec-Fetch-Site': 'same-origin',
      // cf_clearance is origin-bound (C2/INV-4). Never attach it to a
      // non-site host, including a future Dio fallback target.
      if (clearance != null && (uri == null || _isSiteHost(uri.host)))
        'Cookie': 'cf_clearance=${clearance.cookieValue}',
    };
  }

  Future<String> clearanceUserAgent() async {
    final clearance = await _clearance.current();
    return clearance?.userAgent ?? kDefaultUserAgent;
  }

  Future<Response<String>> getText(
    Uri uri, {
    CancelToken? cancelToken,
    bool attachClearance = true,
    String? userAgent,
    String? referer,
  }) {
    return _withRetry(
      uri: uri,
      (options) => _send(uri, options, cancelToken),
      attachClearance: attachClearance,
      userAgent: userAgent,
      referer: referer,
    );
  }

  Future<Response<String>> _send(
    Uri uri,
    Options options,
    CancelToken? cancelToken,
  ) {
    final transport = _siteTransport;
    if (transport != null && _isKwikHost(uri.host)) {
      return transport.getPageHtml(uri, cancelToken: cancelToken);
    }
    if (transport != null && _isSiteHost(uri.host)) {
      final headers = <String, String>{};
      options.headers?.forEach((key, value) {
        if (value != null) headers[key] = '$value';
      });
      return transport.getText(uri, headers: headers, cancelToken: cancelToken);
    }
    return _dio.get<String>(
      uri.toString(),
      options: options,
      cancelToken: cancelToken,
    );
  }

  Future<Map<String, dynamic>> getJson(
    Uri uri, {
    CancelToken? cancelToken,
    bool attachClearance = true,
  }) async {
    final response = await getText(
      uri,
      cancelToken: cancelToken,
      attachClearance: attachClearance,
    );
    final body = response.data ?? '';
    if (looksLikeChallengeBody(body)) {
      throw const ChallengeRequiredException('Challenge page instead of JSON');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (error) {
      throw ParseException('Invalid JSON from $uri.path', cause: error);
    }
    if (decoded is! Map<String, dynamic>) {
      throw ParseException('Expected a JSON object from ${uri.path}');
    }
    return decoded;
  }

  /// Raw bytes for CDN payloads (HLS playlists, segments, decryption keys).
  ///
  /// Raw bytes for CDN payloads (HLS segments, decryption keys). The site
  /// transport handles them because media CDNs reject Dart's TLS fingerprint
  /// (the browser engine passes); without a transport this uses Dio.
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    CancelToken? cancelToken,
    String? userAgent,
    String? referer,
    Map<String, String> extraHeaders = const {},
  }) {
    final transport = _siteTransport;
    return _withRetry<List<int>>(
      uri: uri,
      (options) {
        if (transport != null) {
          final headers = <String, String>{
            for (final entry
                in (options.headers ?? const <String, dynamic>{}).entries)
              if (entry.value != null) entry.key: '${entry.value}',
          };
          return transport.getBytes(
            uri,
            headers: headers,
            cancelToken: cancelToken,
          );
        }
        return _dio.get<List<int>>(
          uri.toString(),
          options: options,
          cancelToken: cancelToken,
        );
      },
      attachClearance: false,
      userAgent: userAgent,
      referer: referer,
      responseType: ResponseType.bytes,
      extraHeaders: extraHeaders,
      // Single retry owner (decision D5, D-15): the segment downloader
      // owns retries; media byte requests use one attempt at the HTTP layer.
      maxAttempts: 1,
      cancelToken: cancelToken,
    );
  }

  Future<Response<T>> _withRetry<T>(
    Future<Response<T>> Function(Options options) send, {
    required Uri uri,
    required bool attachClearance,
    String? userAgent,
    String? referer,
    ResponseType responseType = ResponseType.plain,
    Map<String, String> extraHeaders = const {},
    int? maxAttempts,
    CancelToken? cancelToken,
  }) async {
    final attempts = maxAttempts ?? retry.attempts;
    final deadline = DateTime.now().add(retry.overallTimeout);
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      if (attempt > 1 && DateTime.now().isAfter(deadline)) break;
      try {
        final headers = await _headers(
          attachClearance: attachClearance,
          uri: uri,
        );
        if (userAgent != null) headers['User-Agent'] = userAgent;
        if (referer != null) headers['Referer'] = referer;
        headers.addAll(extraHeaders);
        if (kDebugMode) {
          debugPrint(
            'PaheHTTP ${uri.host}${uri.path} attempt=$attempt '
            'cookie=${headers.containsKey('Cookie')} '
            'ua=${headers['User-Agent']}',
          );
        }
        final response = await send(
          Options(responseType: responseType, headers: headers),
        );
        final data = response.data;
        if (kDebugMode) {
          debugPrint(
            'PaheHTTP ${uri.host}${uri.path} status=${response.statusCode}',
          );
        }
        if (data is String && looksLikeChallengeBody(data)) {
          await _clearance.invalidate();
          throw const ChallengeRequiredException();
        }
        return response;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error)) rethrow;
        final status = error.response?.statusCode;
        if (kDebugMode && status == 403) {
          final raw = error.response?.data;
          final body = raw is List<int>
              ? utf8.decode(raw, allowMalformed: true)
              : raw?.toString() ?? '';
          debugPrint(
            'PaheHTTP 403 body: '
            '${body.length > 200 ? body.substring(0, 200) : body}',
          );
        }
        // Scope challenge handling to site hosts (audit N6). A 403 from a
        // media CDN means the stream URL expired; it must NOT invalidate the
        // Cloudflare clearance cookie.
        if (status == 403 && _isSiteHost(uri.host)) {
          await _clearance.invalidate();
          throw const ChallengeRequiredException();
        }
        // Preserve the real error for every exit path (P6.5 ARCH-03): the
        // previous code recorded it only on this branch, so a single-attempt
        // request that slept and then fell out of the loop threw with a null
        // cause.
        lastError = _toAppException(error);
        if (!_isRetryable(status) || attempt >= attempts) {
          break;
        }
        // Cap Retry-After at the policy maximum (P6.5 ARCH-03): an uncapped
        // server value once stalled a single-attempt media request for the
        // server's full delay while it held a transport slot.
        final requested =
            _retryAfter(error) ?? retry.delayForAttempt(attempt, _random);
        var delay = requested > retry.maxDelay ? retry.maxDelay : requested;
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) break;
        if (delay > remaining) delay = remaining;
        // Prompt cancellation (swarm C2-05): racing the sleep against the
        // cancel token instead of waking only when the full delay elapses.
        await _sleepCancellable(delay, cancelToken);
        if (cancelToken?.isCancelled ?? false) {
          throw DioException(
            requestOptions: error.requestOptions,
            type: DioExceptionType.cancel,
          );
        }
      }
    }
    throw lastError is AppException
        ? lastError
        : NetworkException('Request failed', cause: lastError);
  }

  Future<void> _sleepCancellable(Duration delay, CancelToken? cancelToken) {
    if (cancelToken == null) return _sleep(delay);
    return Future.any([_sleep(delay), cancelToken.whenCancel.then((_) {})]);
  }

  bool _isRetryable(int? status) {
    if (status == null) return true;
    if (status == 429) return true;
    if (status >= 500) return true;
    return false;
  }

  Duration? _retryAfter(DioException error) {
    final header = error.response?.headers.value('retry-after');
    if (header == null) return null;
    final seconds = int.tryParse(header);
    if (seconds != null) return Duration(seconds: seconds);
    return null;
  }

  AppException _toAppException(DioException error) {
    final status = error.response?.statusCode;
    // Host + path only (swarm C2-09): the full URI embeds signed query
    // tokens, and these messages reach logs through the HLS proxy.
    final uri = error.requestOptions.uri;
    final where = '${uri.host}${uri.path}';
    if (status != null) {
      return NetworkException('HTTP $status for $where');
    }
    return NetworkException('Network error for $where', cause: error);
  }
}
