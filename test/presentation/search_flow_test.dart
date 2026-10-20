import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/domain/errors.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/presentation/providers/network_providers.dart';
import 'package:pahebatcher/presentation/screens/search_screen.dart';

final Anime kAnime = Anime(
  sessionId: 'anime-1',
  title: 'Naruto',
  pageUrl: Uri.parse('https://animepahe.pw/anime/anime-1'),
  year: 2002,
  type: 'TV',
  episodeCount: 220,
);

AnimeDetail buildDetail() {
  return AnimeDetail(
    anime: kAnime,
    releases: [
      AnimeRelease(
        number: 1,
        sessionId: 'ep-1',
        animeSessionId: 'anime-1',
        audio: AudioVariant.sub,
        playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-1'),
        title: 'Enter Naruto',
        fansub: 'SubsPlease',
      ),
      AnimeRelease(
        number: 2,
        sessionId: 'ep-2',
        animeSessionId: 'anime-1',
        audio: AudioVariant.dub,
        playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-2'),
      ),
    ],
    currentPage: 1,
    lastPage: 1,
    totalEpisodes: 2,
  );
}

class FakeAnimePaheRepository implements AnimePaheRepository {
  List<Anime> searchResults = [kAnime];
  AppException? searchError;
  int fetchCalls = 0;

  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) async {
    final error = searchError;
    if (error != null) throw error;
    return searchResults;
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
  }) async {
    fetchCalls++;
    return buildDetail();
  }

  @override
  Future<StreamInfo> resolveStream(
    AnimeRelease release, {
    int quality = 1080,
    CancelToken? cancel,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Set<AudioVariant>> availableAudio(
    AnimeRelease release, {
    CancelToken? cancel,
  }) async {
    return {release.audio};
  }
}

void main() {
  late FakeAnimePaheRepository repository;

  setUp(() {
    repository = FakeAnimePaheRepository();
  });

  Future<void> pumpSearch(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animePaheRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: SearchScreen()),
      ),
    );
    await tester.pump();
  }

  Future<void> typeQuery(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(const ValueKey('search-field')), query);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('search shows result cards and opens the detail screen', (
    tester,
  ) async {
    await pumpSearch(tester);
    await typeQuery(tester, 'naruto');

    expect(find.text('Naruto'), findsWidgets);
    expect(find.text('2002 \u00b7 TV \u00b7 220 ep'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('anime-card-anime-1')));
    await tester.pumpAndSettle();

    expect(find.text('Enter Naruto'), findsOneWidget);
    expect(find.text('SUB'), findsWidgets);
    expect(find.text('DUB'), findsWidgets);
    expect(repository.fetchCalls, 1);
  });

  testWidgets('episodes list newest first and toggle order', (tester) async {
    await pumpSearch(tester);
    await typeQuery(tester, 'naruto');
    await tester.tap(find.byKey(const ValueKey('anime-card-anime-1')));
    await tester.pumpAndSettle();

    List<String?> tileKeys() => tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.key as ValueKey<String>?)?.value)
        .toList();

    expect(tileKeys().first, 'release-ep-2');

    await tester.tap(find.byKey(const ValueKey('episode-order-toggle')));
    await tester.pump();

    expect(tileKeys().first, 'release-ep-1');
  });

  testWidgets('empty results show the empty state', (tester) async {
    repository.searchResults = [];
    await pumpSearch(tester);
    await typeQuery(tester, 'zzz');

    expect(find.text('No results'), findsOneWidget);
  });

  testWidgets('challenge error offers the solve button', (tester) async {
    repository.searchError = const ChallengeRequiredException();
    await pumpSearch(tester);
    await typeQuery(tester, 'naruto');

    expect(find.text('Browser check required'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('error-solve-challenge')),
      findsOneWidget,
    );
  });
}
