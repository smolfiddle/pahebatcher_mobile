import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/services/hls_proxy.dart';

void main() {
  final master = Uri.parse(
    'https://cdn.example.com/show/master.m3u8?token=master',
  );
  final variant = Uri.parse(
    'https://cdn.example.com/show/1080/index.m3u8?token=variant',
  );
  final key = Uri.parse('https://cdn.example.com/show/1080/key.bin?token=key');
  final segment = Uri.parse(
    'https://cdn.example.com/show/1080/seg1.ts?token=seg',
  );
  final headers = {'User-Agent': 'Test UA', 'Referer': 'https://kwik.si/e/abc'};

  StreamInfo stream() => StreamInfo(
    m3u8Url: master,
    audio: AudioVariant.sub,
    headers: headers,
    resolvedAt: DateTime(2026, 10, 20),
  );

  Future<({HttpClientResponse response, Uint8List body})> get(
    HttpClient client,
    Uri uri, {
    String? range,
  }) async {
    final request = await client.getUrl(uri);
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close();
    final builder = BytesBuilder(copy: false);
    await response.forEach(builder.add);
    return (response: response, body: builder.takeBytes());
  }

  test('rewrites playlists and proxies keys and segments', () async {
    final calls = <Uri>[];
    final client = HttpClient();
    addTearDown(client.close);
    final proxy = HlsProxyServer(
      fetch: (uri, requestedHeaders, cancelToken) async {
        calls.add(uri);
        expect(requestedHeaders, equals(headers));
        if (uri == master) {
          return Uint8List.fromList(
            utf8.encode(
              '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=1920x1080\n'
              '1080/index.m3u8?token=variant\n',
            ),
          );
        }
        if (uri == variant) {
          return Uint8List.fromList(
            utf8.encode(
              '#EXTM3U\n'
              '#EXT-X-VERSION:3\n'
              '#EXT-X-KEY:METHOD=AES-128,URI="key.bin?token=key"\n'
              '#EXTINF:4.0,\n'
              'seg1.ts?token=seg\n'
              '#EXT-X-ENDLIST\n',
            ),
          );
        }
        if (uri == key) {
          return Uint8List.fromList(List<int>.generate(16, (i) => i));
        }
        if (uri == segment) {
          return Uint8List.fromList(List<int>.generate(10, (i) => i));
        }
        fail('unexpected upstream request: $uri');
      },
    );
    addTearDown(proxy.stop);

    final local = await proxy.start(stream());

    expect(local.host, '127.0.0.1');
    expect(local.pathSegments.first, matches(RegExp(r'^[0-9a-f]{32}$')));
    final root = await get(client, local);
    expect(root.response.statusCode, HttpStatus.ok);
    expect(
      root.response.headers.contentType?.mimeType,
      'application/vnd.apple.mpegurl',
    );
    final rootText = utf8.decode(root.body);
    expect(rootText, contains('http://127.0.0.1:${local.port}/'));

    final variantLine = rootText
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
    final variantLocal = Uri.parse(variantLine);
    final media = await get(client, variantLocal);
    final mediaText = utf8.decode(media.body);
    expect(media.response.statusCode, HttpStatus.ok);

    final keyUri = RegExp(r'URI="([^"]+)"').firstMatch(mediaText)!.group(1)!;
    expect(keyUri, startsWith('http://127.0.0.1:${local.port}/'));
    final keyLocal = Uri.parse(keyUri);
    final segmentLine = mediaText
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
    final segmentLocal = Uri.parse(segmentLine);
    expect(segmentLocal.query, isEmpty);

    final segmentBody = await get(client, segmentLocal);
    expect(segmentBody.response.statusCode, HttpStatus.ok);
    expect(segmentBody.response.headers.contentType?.mimeType, 'video/mp2t');
    expect(segmentBody.body, List<int>.generate(10, (i) => i));

    final ranged = await get(client, segmentLocal, range: 'bytes=2-5');
    expect(ranged.response.statusCode, HttpStatus.partialContent);
    expect(ranged.body, [2, 3, 4, 5]);
    expect(
      ranged.response.headers.value(HttpHeaders.contentRangeHeader),
      'bytes 2-5/10',
    );

    // Suffix range longer than the body: whole representation as 206
    // (swarm C2-17), not a 200 fallback.
    final suffix = await get(client, segmentLocal, range: 'bytes=-999999');
    expect(suffix.response.statusCode, HttpStatus.partialContent);
    expect(suffix.body, List<int>.generate(10, (i) => i));
    expect(
      suffix.response.headers.value(HttpHeaders.contentRangeHeader),
      'bytes 0-9/10',
    );

    final keyBody = await get(client, keyLocal);
    expect(keyBody.response.statusCode, HttpStatus.ok);
    expect(keyBody.body, List<int>.generate(16, (i) => i));

    expect(calls, [master, variant, segment, segment, segment, key]);

    final missing = await get(
      client,
      Uri.parse('http://127.0.0.1:${local.port}/not-a-stream'),
    );
    expect(missing.response.statusCode, HttpStatus.notFound);
  });

  test(
    're-resolves an expired CDN token and keeps serving the local URL',
    () async {
      final client = HttpClient();
      addTearDown(client.close);
      var resolveCount = 0;
      var segmentAttempts = 0;
      final freshStream = StreamInfo(
        m3u8Url: Uri.parse(
          'https://cdn.example.com/show/index.m3u8?token=fresh',
        ),
        audio: AudioVariant.sub,
        headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/fresh'},
        resolvedAt: DateTime.now(),
      );
      final proxy = HlsProxyServer(
        fetch: (uri, requestedHeaders, cancelToken) async {
          if (uri.path.endsWith('index.m3u8')) {
            final segToken = uri.query == 'token=old' ? 'seg-old' : 'seg-fresh';
            return Uint8List.fromList(
              utf8.encode(
                '#EXTM3U\n#EXTINF:4.0,\n'
                'seg1.ts?token=$segToken\n#EXT-X-ENDLIST\n',
              ),
            );
          }
          if (uri.path.endsWith('seg1.ts')) {
            segmentAttempts++;
            if (segmentAttempts == 1) {
              // An expired CDN token returns a short HTML challenge body.
              return Uint8List.fromList(
                utf8.encode('<html>Access Denied</html>'),
              );
            }
            return Uint8List.fromList([1, 2, 3]);
          }
          fail('unexpected upstream request: $uri');
        },
        resolver: () async {
          resolveCount++;
          return freshStream;
        },
      );
      addTearDown(proxy.stop);

      final local = await proxy.start(
        StreamInfo(
          m3u8Url: Uri.parse(
            'https://cdn.example.com/show/index.m3u8?token=old',
          ),
          audio: AudioVariant.sub,
          headers: headers,
          resolvedAt: DateTime.now(),
        ),
      );
      final media = await get(client, local);
      final segmentLine = utf8
          .decode(media.body)
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
      final segment = await get(client, Uri.parse(segmentLine));

      expect(segment.response.statusCode, HttpStatus.ok);
      expect(segment.body, [1, 2, 3]);
      expect(resolveCount, 1);
      expect(segmentAttempts, 2);
    },
  );

  test('a real CDN 403 triggers re-resolve and recovers the segment', () async {
    final client = HttpClient();
    addTearDown(client.close);
    var resolveCount = 0;
    var segmentAttempts = 0;
    final proxy = HlsProxyServer(
      fetch: (uri, requestedHeaders, cancelToken) async {
        if (uri.path.endsWith('index.m3u8')) {
          final segToken = uri.query == 'token=old' ? 'seg-old' : 'seg-fresh';
          return Uint8List.fromList(
            utf8.encode(
              '#EXTM3U\n#EXTINF:4.0,\n'
              'seg1.ts?token=$segToken\n#EXT-X-ENDLIST\n',
            ),
          );
        }
        if (uri.path.endsWith('seg1.ts')) {
          segmentAttempts++;
          // A real 403 arrives as an exception with no body — the case that
          // used to bypass re-resolve entirely and hand mpv a bare 502.
          if (segmentAttempts == 1) {
            throw const HlsFetchException(403, message: 'Forbidden');
          }
          return Uint8List.fromList([4, 5, 6]);
        }
        fail('unexpected upstream request: $uri');
      },
      resolver: () async {
        resolveCount++;
        return StreamInfo(
          m3u8Url: Uri.parse(
            'https://cdn.example.com/show/index.m3u8?token=fresh',
          ),
          audio: AudioVariant.sub,
          headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/f'},
          resolvedAt: DateTime.now(),
        );
      },
    );
    addTearDown(proxy.stop);

    final local = await proxy.start(
      StreamInfo(
        m3u8Url: Uri.parse('https://cdn.example.com/show/index.m3u8?token=old'),
        audio: AudioVariant.sub,
        headers: headers,
        resolvedAt: DateTime.now(),
      ),
    );
    final media = await get(client, local);
    final segmentLine = utf8
        .decode(media.body)
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
    final segment = await get(client, Uri.parse(segmentLine));

    expect(segment.response.statusCode, HttpStatus.ok);
    expect(segment.body, [4, 5, 6]);
    expect(resolveCount, 1);
    expect(segmentAttempts, 2);
  });

  test('re-resolve refreshes AES key URIs, not just segment URIs', () async {
    // Swarm C2-04: _freshUrisByPath used to skip every '#' line, so the
    // EXT-X-KEY route kept its expired token while segments recovered.
    final client = HttpClient();
    addTearDown(client.close);
    var segmentAttempts = 0;
    final keyCalls = <Uri>[];
    final proxy = HlsProxyServer(
      fetch: (uri, requestedHeaders, cancelToken) async {
        if (uri.path.endsWith('index.m3u8')) {
          final fresh = uri.query != 'token=old';
          return Uint8List.fromList(
            utf8.encode(
              '#EXTM3U\n'
              '#EXT-X-KEY:METHOD=AES-128,URI="key.bin?token=${fresh ? 'key-fresh' : 'key-old'}"\n'
              '#EXTINF:4.0,\n'
              'seg1.ts?token=${fresh ? 'seg-fresh' : 'seg-old'}\n'
              '#EXT-X-ENDLIST\n',
            ),
          );
        }
        if (uri.path.endsWith('key.bin')) {
          keyCalls.add(uri);
          return Uint8List.fromList(List<int>.generate(16, (i) => i));
        }
        if (uri.path.endsWith('seg1.ts')) {
          segmentAttempts++;
          if (segmentAttempts == 1) {
            throw const HlsFetchException(403, message: 'Forbidden');
          }
          return Uint8List.fromList([7, 8, 9]);
        }
        fail('unexpected upstream request: $uri');
      },
      resolver: () async => StreamInfo(
        m3u8Url: Uri.parse(
          'https://cdn.example.com/show/index.m3u8?token=fresh',
        ),
        audio: AudioVariant.sub,
        headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/f'},
        resolvedAt: DateTime.now(),
      ),
    );
    addTearDown(proxy.stop);

    final local = await proxy.start(
      StreamInfo(
        m3u8Url: Uri.parse('https://cdn.example.com/show/index.m3u8?token=old'),
        audio: AudioVariant.sub,
        headers: headers,
        resolvedAt: DateTime.now(),
      ),
    );
    final media = await get(client, local);
    final segmentLine = utf8
        .decode(media.body)
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
    final segment = await get(client, Uri.parse(segmentLine));
    expect(segment.response.statusCode, HttpStatus.ok);

    // Playlists were invalidated by the refresh; re-reading yields the
    // fresh key route, whose upstream token must be the fresh one.
    final refreshed = await get(client, local);
    final keyLine = RegExp(
      r'URI="([^"]+)"',
    ).firstMatch(utf8.decode(refreshed.body))!.group(1)!;
    final keyBody = await get(client, Uri.parse(keyLine));

    expect(keyBody.response.statusCode, HttpStatus.ok);
    expect(keyCalls, isNotEmpty);
    expect(keyCalls.last.query, 'token=key-fresh');
  });

  test(
    're-resolve uses the fresh playlist token, not the master token',
    () async {
      final client = HttpClient();
      addTearDown(client.close);
      final segmentQueries = <String>[];
      final freshStream = StreamInfo(
        m3u8Url: Uri.parse(
          'https://cdn.example.com/show/index.m3u8?token=fresh-token',
        ),
        audio: AudioVariant.sub,
        headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/fresh'},
        resolvedAt: DateTime.now(),
      );
      final proxy = HlsProxyServer(
        fetch: (uri, requestedHeaders, cancelToken) async {
          if (uri.path.endsWith('index.m3u8')) {
            final segToken = uri.query == 'token=old-token'
                ? 'seg-old'
                : 'seg-fresh';
            return Uint8List.fromList(
              utf8.encode(
                '#EXTM3U\n#EXTINF:4.0,\n'
                'seg1.ts?token=$segToken\n#EXT-X-ENDLIST\n',
              ),
            );
          }
          if (uri.path.endsWith('seg1.ts')) {
            segmentQueries.add(uri.query);
            if (segmentQueries.length == 1) {
              return Uint8List.fromList(
                utf8.encode('<html>Access Denied</html>'),
              );
            }
            return Uint8List.fromList([9, 8, 7]);
          }
          fail('unexpected upstream request: $uri');
        },
        resolver: () async => freshStream,
      );
      addTearDown(proxy.stop);

      final local = await proxy.start(
        StreamInfo(
          m3u8Url: Uri.parse(
            'https://cdn.example.com/show/index.m3u8?token=old-token',
          ),
          audio: AudioVariant.sub,
          headers: headers,
          resolvedAt: DateTime.now(),
        ),
      );
      final media = await get(client, local);
      final segmentLine = utf8
          .decode(media.body)
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
      final segment = await get(client, Uri.parse(segmentLine));

      expect(segment.response.statusCode, HttpStatus.ok);
      expect(segment.body, [9, 8, 7]);
      expect(segmentQueries, hasLength(2));
      // The CDN signs each file independently; the segment's fresh token comes
      // from the freshly fetched playlist, never from the master playlist.
      expect(segmentQueries.last, 'token=seg-fresh');
      expect(segmentQueries.first, 'token=seg-old');
    },
  );

  test(
    're-resolve preserves per-file token and serves a range after expiry',
    () async {
      final client = HttpClient();
      addTearDown(client.close);
      final queries = <String>[];
      final proxy = HlsProxyServer(
        fetch: (uri, requestedHeaders, cancelToken) async {
          if (uri.path.endsWith('index.m3u8')) {
            final segToken = uri.query == 'token=old' ? 'seg-one' : 'seg-two';
            return Uint8List.fromList(
              utf8.encode(
                '#EXTM3U\n#EXTINF:4.0,\n'
                'seg1.ts?token=$segToken\n#EXT-X-ENDLIST\n',
              ),
            );
          }
          if (uri.path.endsWith('seg1.ts')) {
            queries.add(uri.query);
            if (queries.length == 1) {
              throw const HlsFetchException(403);
            }
            return Uint8List.fromList([10, 11, 12, 13, 14]);
          }
          fail('unexpected upstream request: $uri');
        },
        resolver: () async => StreamInfo(
          m3u8Url: Uri.parse(
            'https://cdn.example.com/show/index.m3u8?token=master-fresh',
          ),
          audio: AudioVariant.sub,
          headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/f'},
          resolvedAt: DateTime.now(),
        ),
      );
      addTearDown(proxy.stop);

      final local = await proxy.start(
        StreamInfo(
          m3u8Url: Uri.parse(
            'https://cdn.example.com/show/index.m3u8?token=old',
          ),
          audio: AudioVariant.sub,
          headers: headers,
          resolvedAt: DateTime.now(),
        ),
      );
      final media = await get(client, local);
      final segmentLine = utf8
          .decode(media.body)
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
      // A seek lands on a previously-unfetched segment with a Range request.
      final ranged = await get(
        client,
        Uri.parse(segmentLine),
        range: 'bytes=1-3',
      );

      expect(ranged.response.statusCode, HttpStatus.partialContent);
      expect(ranged.body, [11, 12, 13]);
      expect(queries, hasLength(2));
      // The CDN signed the segment with 'seg-one'; only a session-scoped token
      // should be refreshed from the master, never the file's own token.
      expect(queries.last, 'token=seg-two');
    },
  );

  test('a stalled segment is recovered by re-resolution', () async {
    final client = HttpClient();
    addTearDown(client.close);
    var resolveCount = 0;
    var segmentAttempts = 0;
    final proxy = HlsProxyServer(
      fetch: (uri, requestedHeaders, cancelToken) async {
        if (uri.path.endsWith('index.m3u8')) {
          final segToken = uri.query == 'token=1' ? 'seg-1' : 'seg-2';
          return Uint8List.fromList(
            utf8.encode(
              '#EXTM3U\n#EXTINF:4.0,\n'
              'seg1.ts?token=$segToken\n#EXT-X-ENDLIST\n',
            ),
          );
        }
        if (uri.path.endsWith('seg1.ts')) {
          segmentAttempts++;
          if (segmentAttempts == 1) {
            // A stall at the token boundary: the proxy's 20 s timeout wins,
            // but recovery must still re-resolve instead of giving up.
            throw TimeoutException('upstream stalled');
          }
          return Uint8List.fromList([7, 7, 7]);
        }
        fail('unexpected upstream request: $uri');
      },
      resolver: () async {
        resolveCount++;
        return StreamInfo(
          m3u8Url: Uri.parse('https://cdn.example.com/show/index.m3u8?token=2'),
          audio: AudioVariant.sub,
          headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/f'},
          resolvedAt: DateTime.now(),
        );
      },
    );
    addTearDown(proxy.stop);

    final local = await proxy.start(
      StreamInfo(
        m3u8Url: Uri.parse('https://cdn.example.com/show/index.m3u8?token=1'),
        audio: AudioVariant.sub,
        headers: headers,
        resolvedAt: DateTime.now(),
      ),
    );
    final media = await get(client, local);
    final segmentLine = utf8
        .decode(media.body)
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
    final segment = await get(client, Uri.parse(segmentLine));

    expect(segment.response.statusCode, HttpStatus.ok);
    expect(segment.body, [7, 7, 7]);
    expect(resolveCount, 1);
  });

  test('master playlist route is refreshed on re-resolve', () async {
    final client = HttpClient();
    addTearDown(client.close);
    final masterQueries = <String>[];
    var masterFetches = 0;
    final proxy = HlsProxyServer(
      fetch: (uri, requestedHeaders, cancelToken) async {
        if (uri.path.endsWith('index.m3u8')) {
          masterQueries.add(uri.query);
          masterFetches++;
          // The master token expires on its first refresh; recovery must
          // rebind the root route itself, not only the segment routes.
          if (masterFetches == 2) {
            throw const HlsFetchException(403);
          }
          return Uint8List.fromList(
            utf8.encode('#EXTM3U\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n'),
          );
        }
        if (uri.path.endsWith('seg1.ts')) return Uint8List.fromList([1]);
        fail('unexpected upstream request: $uri');
      },
      resolver: () async => StreamInfo(
        m3u8Url: Uri.parse('https://cdn.example.com/show/index.m3u8?token=2'),
        audio: AudioVariant.sub,
        headers: {'User-Agent': 'Fresh UA', 'Referer': 'https://kwik.si/f'},
        resolvedAt: DateTime.now(),
      ),
    );
    addTearDown(proxy.stop);

    final local = await proxy.start(
      StreamInfo(
        m3u8Url: Uri.parse('https://cdn.example.com/show/index.m3u8?token=1'),
        audio: AudioVariant.sub,
        headers: headers,
        resolvedAt: DateTime.now(),
      ),
    );
    // Wait past the 20 s playlist TTL so the next request re-fetches the
    // master, hits the 403, re-resolves and rebinds the root route.
    await Future<void>.delayed(
      HlsProxyServer.playlistCacheTtl + const Duration(milliseconds: 30),
    );
    final refreshed = await get(client, local);
    expect(refreshed.response.statusCode, HttpStatus.ok);
    expect(masterQueries, contains('token=2'));
  });

  test('fetches segment requests concurrently', () async {
    final playlist = Uri.parse('https://cdn.example.com/show/index.m3u8');
    final started = <String>[];
    final release = Completer<void>();
    final client = HttpClient();
    addTearDown(client.close);
    final proxy = HlsProxyServer(
      fetch: (uri, requestedHeaders, cancelToken) async {
        if (uri == playlist) {
          return Uint8List.fromList(
            utf8.encode(
              '#EXTM3U\n'
              '#EXTINF:4.0,\n'
              'seg1.ts\n'
              '#EXTINF:4.0,\n'
              'seg2.ts\n'
              '#EXT-X-ENDLIST\n',
            ),
          );
        }
        started.add(uri.path);
        await release.future;
        return Uint8List.fromList([1, 2, 3]);
      },
    );
    addTearDown(proxy.stop);

    final local = await proxy.start(
      StreamInfo(
        m3u8Url: playlist,
        audio: AudioVariant.sub,
        headers: headers,
        resolvedAt: DateTime(2026, 10, 20),
      ),
    );
    final root = await get(client, local);
    final segments = utf8
        .decode(root.body)
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .map(Uri.parse)
        .toList();

    final first = get(client, segments[0]);
    final second = get(client, segments[1]);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(started, hasLength(2));

    release.complete();
    final responses = await Future.wait([first, second]);
    expect(responses.map((value) => value.response.statusCode), [200, 200]);
  });

  test('rotates the token for each stream', () async {
    final proxy = HlsProxyServer(
      fetch: (uri, headers, cancelToken) async =>
          Uint8List.fromList(utf8.encode('#EXTM3U\n#EXT-X-ENDLIST\n')),
    );
    addTearDown(proxy.stop);

    final first = await proxy.start(stream());
    final second = await proxy.start(stream());

    expect(first.path, isNot(second.path));
  });

  test('starts and stops the keep-alive with the server', () async {
    var started = 0;
    var stopped = 0;
    final proxy = HlsProxyServer(
      fetch: (uri, headers, cancelToken) async =>
          Uint8List.fromList(utf8.encode('#EXTM3U\n#EXT-X-ENDLIST\n')),
      onStarted: (value) async {
        started++;
        expect(value.title, 'Episode 3');
      },
      onStopped: () async => stopped++,
    );
    addTearDown(proxy.stop);

    await proxy.start(
      StreamInfo(
        m3u8Url: master,
        audio: AudioVariant.sub,
        headers: headers,
        resolvedAt: DateTime(2026, 10, 20),
        title: 'Episode 3',
      ),
    );
    expect(started, 1);
    expect(stopped, 0);

    await proxy.stop();
    expect(stopped, 1);
    await proxy.stop();
    expect(stopped, 1);
  });

  test('closes the server when keep-alive startup fails', () async {
    var stopped = 0;
    final proxy = HlsProxyServer(
      fetch: (uri, headers, cancelToken) async =>
          Uint8List.fromList(utf8.encode('#EXTM3U\n#EXT-X-ENDLIST\n')),
      onStarted: (value) async => throw StateError('service denied'),
      onStopped: () async => stopped++,
    );
    addTearDown(proxy.stop);

    await expectLater(proxy.start(stream()), throwsStateError);

    expect(proxy.localUri, isNull);
    expect(stopped, 0);
  });

  test('stops itself after the idle timeout', () async {
    final proxy = HlsProxyServer(
      fetch: (uri, headers, cancelToken) async =>
          Uint8List.fromList(utf8.encode('#EXTM3U\n#EXT-X-ENDLIST\n')),
      idleTimeout: const Duration(milliseconds: 40),
      checkInterval: const Duration(milliseconds: 10),
    );
    addTearDown(proxy.stop);

    await proxy.start(stream());
    expect(proxy.localUri, isNotNull);

    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(proxy.localUri, isNull);
  });
}
