import 'dart:convert';

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/cache/ttl_cache.dart';
import 'package:pahebatcher/data/http/pahe_http_client.dart';
import 'package:pahebatcher/data/http/pahe_transport.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/data/repositories/clearance_store.dart';
import 'package:pahebatcher/data/repositories/cloudflare_repository.dart';
import 'package:pahebatcher/domain/errors.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';

class _FakeCloudflare implements CloudflareRepository {
  @override
  Future<Clearance> ensureClearance({bool force = false}) async {
    throw const ChallengeRequiredException();
  }

  @override
  Future<void> setManual(String cookie, String userAgent) async {}

  @override
  bool get hasValidClearance => false;

  @override
  Future<Clearance?> current({bool force = false}) async => null;

  @override
  Future<void> invalidate() async {}
}

class _RouteTransport implements PaheTransport {
  _RouteTransport(this.routes);

  final Map<String, String> routes;
  final List<Uri> calls = [];

  @override
  Future<Response<String>> getText(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) async {
    calls.add(uri);
    final body = routes[uri.toString()];
    if (body == null) {
      throw NetworkException('No route for $uri');
    }
    return Response<String>(
      requestOptions: RequestOptions(path: uri.toString()),
      statusCode: 200,
      data: body,
    );
  }

  @override
  Future<Response<String>> getPageHtml(Uri uri, {CancelToken? cancelToken}) =>
      getText(uri, cancelToken: cancelToken);

  @override
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<Uint8List> getImageBytes(Uri uri, {CancelToken? cancelToken}) {
    throw UnimplementedError();
  }

  @override
  Future<void> dispose() async {}
}

String _search(List<Map<String, Object>> items) => jsonEncode({'data': items});

String _release({
  required String title,
  required List<Map<String, Object>> episodes,
  int page = 1,
  int lastPage = 1,
  int total = 2,
}) {
  // Live payload shape (captured 2026-10-31): the release API no longer
  // returns a top-level `anime` object (P6.5 ARCH-02). The title reaches the
  // repository as a fetchAnime titleHint from the detail screen instead.
  return jsonEncode({
    'current_page': page,
    'last_page': lastPage,
    'total': total,
    'data': episodes,
  });
}

Map<String, Object> _episode(int number, String session, String audio) {
  return {
    'episode': number,
    'session': session,
    'title': 'Episode $number',
    'fansub': 'SubsPlease',
    'audio': audio,
  };
}

void main() {
  late _RouteTransport transport;
  late DefaultAnimePaheRepository repository;

  DefaultAnimePaheRepository build(_RouteTransport routeTransport) {
    return DefaultAnimePaheRepository(
      http: PaheHttpClient(
        clearance: _FakeCloudflare(),
        siteTransport: routeTransport,
      ),
      searchCache: TtlCache<String, List<Anime>>(
        ttl: const Duration(minutes: 15),
      ),
    );
  }

  test('merges SUB and DUB sessions for the same series', () async {
    transport = _RouteTransport({
      'https://animepahe.pw/api?m=search&q=Naruto': _search([
        {'title': 'Naruto', 'session': 'sub-session'},
        {'title': 'Naruto', 'session': 'dub-session'},
        {'title': 'Naruto Shippuden', 'session': 'spinoff-session'},
      ]),
      'https://animepahe.pw/api?m=release&id=dub-session&sort=episode_asc&page=1':
          _release(
            title: 'Naruto',
            episodes: [
              _episode(1, 'dub-ep-1', 'eng'),
              _episode(2, 'dub-ep-2', 'eng'),
            ],
          ),
      'https://animepahe.pw/api?m=release&id=sub-session&sort=episode_asc&page=1':
          _release(
            title: 'Naruto',
            episodes: [
              _episode(1, 'sub-ep-1', 'jpn'),
              _episode(2, 'sub-ep-2', 'jpn'),
            ],
          ),
    });
    repository = build(transport);

    final detail = await repository.fetchAnime(
      'dub-session',
      titleHint: 'Naruto',
    );

    expect(detail.releases, hasLength(4));
    expect(detail.availableAudio, [AudioVariant.sub, AudioVariant.dub]);
    expect(detail.totalEpisodes, 2);
    expect(
      detail.releases
          .firstWhere((release) => release.audio == AudioVariant.sub)
          .playUrl
          .toString(),
      'https://animepahe.pw/play/sub-session/sub-ep-1',
    );
    expect(
      transport.calls.where((uri) => uri.queryParameters['m'] == 'search'),
      hasLength(1),
    );
  });

  test('reuses discovered sessions on later pages', () async {
    transport = _RouteTransport({
      'https://animepahe.pw/api?m=search&q=Naruto': _search([
        {'title': 'Naruto', 'session': 'sub-session'},
        {'title': 'Naruto', 'session': 'dub-session'},
      ]),
      'https://animepahe.pw/api?m=release&id=dub-session&sort=episode_asc&page=1':
          _release(
            title: 'Naruto',
            episodes: [_episode(1, 'dub-ep-1', 'eng')],
            lastPage: 2,
          ),
      'https://animepahe.pw/api?m=release&id=sub-session&sort=episode_asc&page=1':
          _release(
            title: 'Naruto',
            episodes: [_episode(1, 'sub-ep-1', 'jpn')],
            lastPage: 2,
          ),
      'https://animepahe.pw/api?m=release&id=dub-session&sort=episode_asc&page=2':
          _release(
            title: 'Naruto',
            episodes: [_episode(2, 'dub-ep-2', 'eng')],
            page: 2,
            lastPage: 2,
          ),
      'https://animepahe.pw/api?m=release&id=sub-session&sort=episode_asc&page=2':
          _release(
            title: 'Naruto',
            episodes: [_episode(2, 'sub-ep-2', 'jpn')],
            page: 2,
            lastPage: 2,
          ),
    });
    repository = build(transport);

    await repository.fetchAnime('dub-session', titleHint: 'Naruto');
    final page2 = await repository.fetchAnime('dub-session', page: 2);

    expect(page2.releases, hasLength(2));
    expect(
      transport.calls.where((uri) => uri.queryParameters['m'] == 'search'),
      hasLength(1),
    );
  });

  test('keeps the primary session when discovery fails', () async {
    transport = _RouteTransport({
      'https://animepahe.pw/api?m=release&id=dub-session&sort=episode_asc&page=1':
          _release(title: 'Naruto', episodes: [_episode(1, 'dub-ep-1', 'eng')]),
    });
    repository = build(transport);

    final detail = await repository.fetchAnime('dub-session');

    expect(detail.releases, hasLength(1));
    expect(detail.availableAudio, [AudioVariant.dub]);
  });

  test('requested audio missing fails instead of substituting DUB', () async {
    const playUrl = 'https://animepahe.pw/play/anime-1/ep-1';
    transport = _RouteTransport({
      playUrl:
          '<div id="resolutionMenu">'
          '<button data-src="https://kwik.si/e/dub" data-resolution="1080"'
          ' data-audio="eng">1080p \u00b7 Dub</button>'
          '</div>',
    });
    repository = build(transport);

    await expectLater(
      repository.resolveStream(
        AnimeRelease(
          number: 1,
          sessionId: 'ep-1',
          animeSessionId: 'anime-1',
          audio: AudioVariant.sub,
          playUrl: Uri.parse(playUrl),
        ),
      ),
      throwsA(isA<ExtractionException>()),
    );
  });

  test(
    'unlabeled multiple Kwik links fail instead of guessing audio',
    () async {
      const playUrl = 'https://animepahe.pw/play/anime-1/ep-1';
      transport = _RouteTransport({
        playUrl:
            '<a data-src="https://kwik.si/e/aaa">a</a>'
            '<a data-src="https://kwik.si/e/bbb">b</a>',
      });
      repository = build(transport);

      await expectLater(
        repository.resolveStream(
          AnimeRelease(
            number: 1,
            sessionId: 'ep-1',
            animeSessionId: 'anime-1',
            audio: AudioVariant.dub,
            playUrl: Uri.parse(playUrl),
          ),
        ),
        throwsA(isA<AudioUnavailableException>()),
      );
    },
  );

  test('single unlabeled Kwik link resolves at the release audio', () async {
    const playUrl = 'https://animepahe.pw/play/anime-1/ep-1';
    transport = _RouteTransport({
      playUrl: '<a data-src="https://kwik.si/e/onlyone">w</a>',
      'https://kwik.si/e/onlyone':
          '<script>var s = "https://cdn.example.com/master.m3u8";</script>',
    });
    repository = build(transport);

    final stream = await repository.resolveStream(
      AnimeRelease(
        number: 1,
        sessionId: 'ep-1',
        animeSessionId: 'anime-1',
        audio: AudioVariant.dub,
        playUrl: Uri.parse(playUrl),
      ),
    );

    expect(stream.audio, AudioVariant.dub);
    expect(stream.m3u8Url.toString(), 'https://cdn.example.com/master.m3u8');
  });

  test('drift tripwire: unparseable items surface as ParseException', () async {
    transport = _RouteTransport({
      'https://animepahe.pw/api?m=release&id=x&sort=episode_asc&page=1':
          jsonEncode({
            'current_page': 1,
            'last_page': 1,
            'total': 2,
            'data': [
              {'garbage': true},
              {'garbage': true},
            ],
          }),
    });
    repository = build(transport);

    await expectLater(
      repository.fetchAnime('x'),
      throwsA(isA<ParseException>()),
    );
  });
}
