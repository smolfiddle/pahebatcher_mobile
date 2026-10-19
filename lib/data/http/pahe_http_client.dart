import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../domain/errors.dart';
import '../repositories/cloudflare_repository.dart';
import 'challenge_detection.dart';
import 'pahe_transport.dart';

const String kDefaultUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/134.0.0.0 Mobile Safari/537.36';

class RetryPolicy {
  const RetryPolicy({
    this.attempts = 5,
    this.baseDelay = const Duration(seconds: 1),
    this.maxDelay = const Duration(seconds: 30),
    this.jitter = 0.2,
  });

  final int attempts;
  final Duration baseDelay;
  final Duration maxDelay;
  final double jitter;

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
       _dio = dio ?? Dio(),
       _siteTransport = siteTransport,
       _random = random ?? Random(),
       _sleep = sleep ?? Future<void>.delayed;

  final CloudflareRepository _clearance;
  final Dio _dio;
  final PaheTransport? _siteTransport;
  final RetryPolicy retry;
  final Random _random;
  final Future<void> Function(Duration) _sleep;

  static final _siteHostPattern = RegExp(
    r'^(?:[a-z0-9-]+\.)*animepahe\.(?:pw|com|org)$',
  );

  bool _isSiteHost(String host) => _siteHostPattern.hasMatch(host);

  Future<Map<String, String>> _headers({
    required bool attachClearance,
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
      if (clearance != null) 'Cookie': 'cf_clearance=${clearance.cookieValue}',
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
    if (transport != null && _isSiteHost(uri.host)) {
      final headers = <String, String>{};
      options.headers?.forEach((key, value) {
        if (value != null) headers[key] = '$value';
      });
      return transport.getText(
        uri,
        headers: headers,
        cancelToken: cancelToken,
      );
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

  Future<Response<String>> _withRetry(
    Future<Response<String>> Function(Options options) send, {
    required Uri uri,
    required bool attachClearance,
    String? userAgent,
    String? referer,
  }) async {
    Object? lastError;
    for (var attempt = 1; attempt <= retry.attempts; attempt++) {
      try {
        final headers = await _headers(attachClearance: attachClearance);
        if (userAgent != null) headers['User-Agent'] = userAgent;
        if (referer != null) headers['Referer'] = referer;
        if (kDebugMode) {
          debugPrint(
            'PaheHTTP ${uri.host}${uri.path} attempt=$attempt '
            'cookie=${headers.containsKey('Cookie')} '
            'ua=${headers['User-Agent']}',
          );
        }
        final response = await send(
          Options(responseType: ResponseType.plain, headers: headers),
        );
        final body = response.data ?? '';
        if (kDebugMode) {
          debugPrint(
            'PaheHTTP ${uri.host}${uri.path} status=${response.statusCode}',
          );
        }
        if (looksLikeChallengeBody(body)) {
          await _clearance.invalidate();
          throw const ChallengeRequiredException();
        }
        return response;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error)) rethrow;
        final status = error.response?.statusCode;
        if (kDebugMode && status == 403) {
          final body = error.response?.data?.toString() ?? '';
          debugPrint(
            'PaheHTTP 403 body: '
            '${body.length > 200 ? body.substring(0, 200) : body}',
          );
        }
        if (status == 403) {
          await _clearance.invalidate();
          throw const ChallengeRequiredException();
        }
        if (!_isRetryable(status) || attempt == retry.attempts) {
          lastError = _toAppException(error);
          break;
        }
        await _sleep(
          _retryAfter(error) ?? retry.delayForAttempt(attempt, _random),
        );
      }
    }
    throw lastError is AppException
        ? lastError
        : NetworkException('Request failed', cause: lastError);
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
    if (status != null) {
      return NetworkException('HTTP $status for ${error.requestOptions.uri}');
    }
    return NetworkException(
      'Network error for ${error.requestOptions.uri}',
      cause: error,
    );
  }
}
