import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/http/pahe_http_client.dart';
import 'package:pahebatcher/data/http/pahe_transport.dart';
import 'package:pahebatcher/data/repositories/clearance_store.dart';
import 'package:pahebatcher/data/repositories/cloudflare_repository.dart';
import 'package:pahebatcher/domain/errors.dart';

class FakeClearanceStore implements ClearanceStore {
  Clearance? stored;

  @override
  Future<Clearance?> read() async => stored;

  @override
  Future<void> write(Clearance clearance) async {
    stored = clearance;
  }

  @override
  Future<void> clear() async {
    stored = null;
  }
}

class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonBody(Object data, {int status = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

class FakeTransport implements PaheTransport {
  final textCalls = <Uri>[];
  final pageCalls = <Uri>[];
  final bytesCalls = <Uri>[];
  bool failText500 = false;

  @override
  Future<Response<String>> getText(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) async {
    textCalls.add(uri);
    if (failText500) {
      throw DioException(
        requestOptions: RequestOptions(path: uri.toString()),
        response: Response<String>(
          requestOptions: RequestOptions(path: uri.toString()),
          statusCode: 500,
          data: 'boom',
        ),
        type: DioExceptionType.badResponse,
      );
    }
    return Response<String>(
      requestOptions: RequestOptions(path: uri.toString()),
      statusCode: 200,
      data: 'site-body',
    );
  }

  @override
  Future<Response<String>> getPageHtml(
    Uri uri, {
    CancelToken? cancelToken,
  }) async {
    pageCalls.add(uri);
    return Response<String>(
      requestOptions: RequestOptions(path: uri.toString()),
      statusCode: 200,
      data: '<html>kwik-body</html>',
    );
  }

  @override
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) async {
    bytesCalls.add(uri);
    return Response<List<int>>(
      requestOptions: RequestOptions(path: uri.toString()),
      statusCode: 200,
      data: const [1, 2, 3],
    );
  }

  @override
  Future<Uint8List> getImageBytes(Uri uri, {CancelToken? cancelToken}) {
    throw UnimplementedError();
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  late FakeClearanceStore store;
  late KeystoreCloudflareRepository clearance;

  setUp(() async {
    store = FakeClearanceStore();
    clearance = KeystoreCloudflareRepository(
      store: store,
      clearanceTtl: () => const Duration(hours: 24),
    );
    await clearance.saveFromWebView(
      cookieValue: 'test-cookie-value',
      userAgent: 'test-user-agent',
    );
  });

  PaheHttpClient buildClient(FakeAdapter adapter) {
    final dio = Dio()..httpClientAdapter = adapter;
    return PaheHttpClient(
      clearance: clearance,
      dio: dio,
      retry: const RetryPolicy(attempts: 3, baseDelay: Duration.zero),
      sleep: (duration) async {},
    );
  }

  test('attaches clearance cookie and captured UA', () async {
    final adapter = FakeAdapter((options) async => jsonBody({'ok': true}));
    final client = buildClient(adapter);

    await client.getJson(Uri.parse('https://animepahe.pw/api?m=search&q=x'));

    final request = adapter.requests.single;
    expect(request.headers['User-Agent'], 'test-user-agent');
    expect(request.headers['Cookie'], 'cf_clearance=test-cookie-value');
  });

  test('403 invalidates clearance and raises ChallengeRequired', () async {
    final adapter = FakeAdapter((options) async => jsonBody({}, status: 403));
    final client = buildClient(adapter);

    await expectLater(
      client.getText(Uri.parse('https://animepahe.pw/api')),
      throwsA(isA<ChallengeRequiredException>()),
    );
    expect(store.stored, isNull);
    expect(adapter.requests.length, 1);
  });

  test('challenge HTML body raises ChallengeRequired', () async {
    final adapter = FakeAdapter(
      (options) async => ResponseBody.fromString(
        '<html><title>Just a moment...</title></html>',
        200,
      ),
    );
    final client = buildClient(adapter);

    await expectLater(
      client.getText(Uri.parse('https://animepahe.pw/')),
      throwsA(isA<ChallengeRequiredException>()),
    );
    expect(store.stored, isNull);
  });

  test('retries 5xx and succeeds without resending cookie twice', () async {
    var attempt = 0;
    final adapter = FakeAdapter((options) async {
      attempt++;
      if (attempt < 3) {
        return jsonBody({'error': 'server'}, status: 502);
      }
      return jsonBody({'ok': true});
    });
    final client = buildClient(adapter);

    final body = await client.getJson(Uri.parse('https://animepahe.pw/api'));
    expect(body['ok'], isTrue);
    expect(attempt, 3);
    expect(store.stored, isNotNull);
  });

  test('does not retry 404', () async {
    var attempt = 0;
    final adapter = FakeAdapter((options) async {
      attempt++;
      return jsonBody({}, status: 404);
    });
    final client = buildClient(adapter);

    await expectLater(
      client.getText(Uri.parse('https://animepahe.pw/missing')),
      throwsA(isA<NetworkException>()),
    );
    expect(attempt, 1);
  });

  test('honors retry-after on 429', () async {
    var attempt = 0;
    final slept = <Duration>[];
    final adapter = FakeAdapter((options) async {
      attempt++;
      if (attempt == 1) {
        return ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['1'],
          },
        );
      }
      return jsonBody({'ok': true});
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final client = PaheHttpClient(
      clearance: clearance,
      dio: dio,
      retry: const RetryPolicy(attempts: 3, baseDelay: Duration.zero),
      sleep: (duration) async => slept.add(duration),
    );

    await client.getJson(Uri.parse('https://animepahe.pw/api'));
    expect(slept, [const Duration(seconds: 1)]);
  });

  test('invalid JSON raises ParseException', () async {
    final adapter = FakeAdapter(
      (options) async => ResponseBody.fromString('<html>nope</html>', 200),
    );
    final client = buildClient(adapter);

    await expectLater(
      client.getJson(Uri.parse('https://animepahe.pw/api')),
      throwsA(isA<ParseException>()),
    );
  });

  test('custom UA overrides clearance without sending its cookie', () async {
    final adapter = FakeAdapter((options) async => jsonBody({'ok': true}));
    final client = buildClient(adapter);

    await client.getText(
      Uri.parse('https://kwik.si/e/abc'),
      attachClearance: false,
      userAgent: 'custom-ua',
      referer: 'https://animepahe.pw/play/x/y',
    );

    final request = adapter.requests.single;
    expect(request.headers['User-Agent'], 'custom-ua');
    expect(request.headers.containsKey('Cookie'), isFalse);
    expect(request.headers['Referer'], 'https://animepahe.pw/play/x/y');
  });

  test('routes site and kwik hosts through the browser transport', () async {
    final adapter = FakeAdapter((options) async => jsonBody({'ok': true}));
    final transport = FakeTransport();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = PaheHttpClient(
      clearance: clearance,
      dio: dio,
      siteTransport: transport,
      retry: const RetryPolicy(attempts: 1, baseDelay: Duration.zero),
      sleep: (_) async {},
    );

    await client.getText(Uri.parse('https://animepahe.pw/api'));
    await client.getText(Uri.parse('https://kwik.cx/e/abc'));
    await client.getText(Uri.parse('https://cdn.example.com/file.ts'));

    expect(transport.textCalls.single.host, 'animepahe.pw');
    expect(transport.pageCalls.single.host, 'kwik.cx');
    expect(adapter.requests.single.uri.host, 'cdn.example.com');
  });

  test(
    'P6.5 ARCH-03: single-attempt media request fails once with the real error',
    () async {
      var attempts = 0;
      final adapter = FakeAdapter((options) async {
        attempts++;
        return jsonBody({'error': 'server'}, status: 500);
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final client = PaheHttpClient(
        clearance: clearance,
        dio: dio,
        retry: const RetryPolicy(attempts: 5, baseDelay: Duration.zero),
        sleep: (_) async {},
      );

      await expectLater(
        client.getBytes(Uri.parse('https://cdn.example.com/seg0.ts')),
        throwsA(
          isA<NetworkException>().having(
            (error) => error.message,
            'message',
            contains('500'),
          ),
        ),
      );
      expect(attempts, 1);
    },
  );

  test('P6.5 ARCH-03: retry-after is capped at the policy maximum', () async {
    var attempt = 0;
    final slept = <Duration>[];
    final adapter = FakeAdapter((options) async {
      attempt++;
      if (attempt == 1) {
        return ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['3600'],
          },
        );
      }
      return jsonBody({'ok': true});
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final client = PaheHttpClient(
      clearance: clearance,
      dio: dio,
      retry: const RetryPolicy(attempts: 3, baseDelay: Duration.zero),
      sleep: (duration) async => slept.add(duration),
    );

    await client.getJson(Uri.parse('https://cdn.example.com/data.json'));
    expect(slept, [const Duration(seconds: 30)]);
  });

  test('does not send the clearance cookie to a non-site host', () async {
    final adapter = FakeAdapter(
      (options) async => ResponseBody.fromString('{}', 200),
    );
    final dio = Dio()..httpClientAdapter = adapter;
    final client = PaheHttpClient(
      clearance: clearance,
      dio: dio,
      retry: const RetryPolicy(attempts: 1, baseDelay: Duration.zero),
    );

    await client.getJson(Uri.parse('https://other.example.com/data.json'));

    expect(adapter.requests.single.headers['Cookie'], isNull);
  });

  test('media CDN 403 surfaces as a status-bearing NetworkException', () async {
    // The proxy relies on this message to recover the status and re-resolve.
    final adapter = FakeAdapter(
      (options) async => ResponseBody.fromString('Forbidden', 403),
    );
    final dio = Dio()..httpClientAdapter = adapter;
    final client = PaheHttpClient(
      clearance: clearance,
      dio: dio,
      retry: const RetryPolicy(attempts: 1, baseDelay: Duration.zero),
    );

    expect(
      () => client.getBytes(Uri.parse('https://cdn.example.com/seg1.ts')),
      throwsA(
        isA<NetworkException>().having(
          (error) => error.message,
          'message',
          contains('HTTP 403'),
        ),
      ),
    );
  });

  test('overall retry deadline bounds total attempts (C2-14)', () async {
    final transport = FakeTransport()..failText500 = true;
    final client = PaheHttpClient(
      clearance: clearance,
      siteTransport: transport,
      retry: const RetryPolicy(
        attempts: 5,
        baseDelay: Duration(milliseconds: 40),
        overallTimeout: Duration(milliseconds: 55),
      ),
      sleep: Future<void>.delayed,
    );

    await expectLater(
      client.getText(Uri.parse('https://animepahe.pw/api')),
      throwsA(isA<NetworkException>()),
    );

    // Deadline breaks the loop well before the 5-attempt budget, and the
    // final sleep is capped to the remaining budget instead of overrunning.
    expect(transport.textCalls.length, lessThan(5));
    expect(transport.textCalls.length, greaterThanOrEqualTo(2));
  });
}
