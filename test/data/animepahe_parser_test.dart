import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/scraping/animepahe_parser.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';

const String searchFixture = '''
{
  "data": [
    {
      "session": "0f2a8f0e-1111-2222-3333-444455556666",
      "title": "One Piece",
      "poster": "https://i.animepahe.pw/posters/one-piece.jpg",
      "year": 1999,
      "type": "TV",
      "episodes": 1100,
      "status": "Ongoing"
    },
    {
      "session": "99999999-1111-2222-3333-444455556666",
      "title": "Broken Record",
      "poster": "https://i.animepahe.pw/posters/broken.jpg"
    }
  ],
  "current_page": 1,
  "last_page": 1,
  "total": 2
}
''';

const String releaseFixture = '''
{
  "current_page": 1,
  "last_page": 3,
  "total": 24,
  "anime": {
    "session": "0f2a8f0e-1111-2222-3333-444455556666",
    "title": "Naruto",
    "poster": "https://i.animepahe.pw/posters/naruto.jpg",
    "year": 2002,
    "type": "TV",
    "episodes": 220
  },
  "data": [
    {
      "session": "ep-jpn-1",
      "episode": 1,
      "title": "Enter Naruto",
      "audio": "jpn",
      "fansub": "SubsPlease",
      "snapshot": "https://i.animepahe.pw/snapshots/1.jpg"
    },
    {
      "session": "ep-jpn-1-dub",
      "episode": 1,
      "title": "Enter Naruto DUB",
      "audio": "jpn",
      "fansub": "",
      "snapshot": ""
    },
    {
      "session": "ep-eng-2",
      "episode": 2,
      "title": "?",
      "audio": "eng",
      "fansub": "SubsPlease",
      "snapshot": "snapshots/2.jpg"
    }
  ]
}
''';

const String resolutionFixture = '''
<!doctype html>
<html>
<body>
  <div class="dropdown">
    <div id="resolutionMenu" class="dropdown-menu">
      <button data-src="https://kwik.si/e/abc123" data-resolution="1080"
              data-fansub="SubsPlease" data-audio="jpn">1080p \u00b7 Sub</button>
      <button data-src="https://kwik.si/e/def456" data-resolution="720">720p</button>
      <button data-src="https://kwik.si/e/eng789" class="eng-sub btn">1080p \u00b7 Dub</button>
      <button data-src="https://not-kwik.example/e/xyz" data-resolution="480">480p</button>
      <button>broken</button>
    </div>
  </div>
</body>
</html>
''';

void main() {
  const parser = AnimePaheParser();
  final base = Uri.parse('https://animepahe.pw');

  group('parseSearch', () {
    test('parses anime items with metadata', () {
      final json = jsonDecode(searchFixture) as Map<String, dynamic>;
      final results = parser.parseSearch(json, base: base);

      expect(results, hasLength(2));
      final onePiece = results.first;
      expect(onePiece.sessionId, '0f2a8f0e-1111-2222-3333-444455556666');
      expect(onePiece.title, 'One Piece');
      expect(onePiece.year, 1999);
      expect(onePiece.type, 'TV');
      expect(onePiece.episodeCount, 1100);
      expect(
        onePiece.pageUrl.toString(),
        'https://animepahe.pw/anime/0f2a8f0e-1111-2222-3333-444455556666',
      );
    });

    test('skips items without a session', () {
      final json = {
        'data': [
          {'title': 'No session'},
          {'session': 'abc', 'title': 'Fine'},
        ],
      };
      final results = parser.parseSearch(json, base: base);
      expect(results.map((anime) => anime.title), ['Fine']);
    });

    test('returns empty list when data is missing', () {
      expect(parser.parseSearch({}, base: base), isEmpty);
    });
  });

  group('parseReleasePage', () {
    late AnimeDetail detail;
    setUpAll(() {
      final json = jsonDecode(releaseFixture) as Map<String, dynamic>;
      final fallback = Anime(
        sessionId: '0f2a8f0e-1111-2222-3333-444455556666',
        title: 'fallback',
        pageUrl: base.replace(
          path: '/anime/0f2a8f0e-1111-2222-3333-444455556666',
        ),
      );
      detail = parser.parseReleasePage(
        json,
        base: base,
        animeSessionId: '0f2a8f0e-1111-2222-3333-444455556666',
        fallbackAnime: fallback,
      )!;
    });

    test('maps pagination and totals', () {
      expect(detail.currentPage, 1);
      expect(detail.lastPage, 3);
      expect(detail.totalEpisodes, 24);
      expect(detail.hasMorePages, isTrue);
    });

    test('uses the anime block for metadata', () {
      expect(detail.anime.title, 'Naruto');
      expect(detail.anime.year, 2002);
    });

    test('keeps both audio variants and heuristics', () {
      final releases = detail.releases;
      expect(releases, hasLength(3));
      expect(releases[0].audio, AudioVariant.sub);
      expect(releases[1].audio, AudioVariant.dub);
      expect(releases[2].audio, AudioVariant.dub);
      expect(detail.availableAudio, [AudioVariant.sub, AudioVariant.dub]);
    });

    test('play url and title handling', () {
      final releases = detail.releases;
      expect(
        releases.first.playUrl.toString(),
        'https://animepahe.pw/play/0f2a8f0e-1111-2222-3333-444455556666/ep-jpn-1',
      );
      expect(releases[0].title, 'Enter Naruto');
      expect(releases[2].title, isNull);
      expect(releases[2].snapshotUrl, isNull);
      expect(releases[0].snapshotUrl, 'https://i.animepahe.pw/snapshots/1.jpg');
    });
  });

  group('parseResolutionButtons', () {
    test('parses kwik buttons with audio and fansub', () {
      final entries = parser.parseResolutionButtons(resolutionFixture);
      expect(entries, hasLength(3));

      expect(entries[0].height, 1080);
      expect(entries[0].kwikUrl, 'https://kwik.si/e/abc123');
      expect(entries[0].isDub, isFalse);
      expect(entries[0].fansub, 'SubsPlease');

      expect(entries[1].height, 720);
      expect(entries[1].isDub, isFalse);

      expect(entries[2].isDub, isTrue);
    });

    test('returns empty when menu missing', () {
      expect(parser.parseResolutionButtons('<html></html>'), isEmpty);
    });
  });
}
