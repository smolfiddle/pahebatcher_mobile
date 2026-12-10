import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/data/repositories/watchlist_repository.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/domain/models/watchlist_entry.dart';
import 'package:pahebatcher/presentation/providers/network_providers.dart';
import 'package:pahebatcher/presentation/providers/watchlist_providers.dart';
import 'package:pahebatcher/presentation/screens/search_screen.dart';
import 'package:pahebatcher/presentation/screens/watchlist_screen.dart';

final Anime _anime = Anime(
  sessionId: 'anime-1',
  title: 'Naruto',
  pageUrl: Uri.parse('https://animepahe.pw/anime/anime-1'),
  year: 2002,
  type: 'TV',
  episodeCount: 220,
);

class _FakeAnimeRepository implements AnimePaheRepository {
  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) async {
    return [_anime];
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
    String? titleHint,
  }) async {
    return AnimeDetail(
      anime: _anime,
      releases: [
        AnimeRelease(
          number: 1,
          sessionId: 'ep-1',
          animeSessionId: 'anime-1',
          audio: AudioVariant.sub,
          playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-1'),
        ),
      ],
      currentPage: 1,
      lastPage: 1,
      totalEpisodes: 1,
    );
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

class _MemoryWatchlistRepository extends WatchlistRepository {
  _MemoryWatchlistRepository()
    : super(directoryProvider: () async => Directory.systemTemp);

  List<WatchlistEntry> entries = const [];

  @override
  Future<List<WatchlistEntry>> load() async => entries;

  @override
  Future<void> save(List<WatchlistEntry> value) async {
    entries = value;
  }

  @override
  Future<List<WatchlistEntry>> update(
    List<WatchlistEntry> Function(List<WatchlistEntry> current) transform,
  ) async {
    entries = transform(entries);
    return entries;
  }
}

void main() {
  late _MemoryWatchlistRepository watchlist;
  late ProviderContainer container;

  setUp(() {
    watchlist = _MemoryWatchlistRepository();
    container = ProviderContainer(
      overrides: [
        animePaheRepositoryProvider.overrideWithValue(_FakeAnimeRepository()),
        watchlistRepositoryProvider.overrideWithValue(watchlist),
      ],
    );
    addTearDown(container.dispose);
  });

  Future<void> pumpSearch(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SearchScreen()),
      ),
    );
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('search-field')),
      'naruto',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.pump();
  }

  // 2026-12-10 debloat: search-card long-press toggle removed (duplicate
  // of the visible bookmark button); the button is the one affordance.
  testWidgets('bookmark button adds a series to the watchlist', (tester) async {
    await pumpSearch(tester);

    await tester.tap(find.byKey(const ValueKey('watchlist-button-anime-1')));
    await tester.pumpAndSettle();

    expect(find.text('Added to Watchlist'), findsOneWidget);
    expect(watchlist.entries, hasLength(1));
    expect(watchlist.entries.single.anime.title, 'Naruto');
    expect(
      container.read(watchlistControllerProvider).valueOrNull,
      hasLength(1),
    );
  });

  testWidgets('detail bookmark toggles the watchlist entry', (tester) async {
    await pumpSearch(tester);
    await tester.tap(find.byKey(const ValueKey('anime-card-anime-1')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('watchlist-toggle')));
    await tester.pumpAndSettle();
    expect(watchlist.entries, hasLength(1));
    expect(find.text('Added to Watchlist'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('watchlist-toggle')));
    await tester.pumpAndSettle();
    expect(watchlist.entries, isEmpty);
    expect(find.text('Removed from Watchlist'), findsOneWidget);
  });

  testWidgets('watchlist screen lists and removes saved series', (
    tester,
  ) async {
    watchlist.entries = [
      WatchlistEntry(anime: _anime, addedAt: DateTime.now()),
    ];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: WatchlistScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('watchlist-anime-1')), findsOneWidget);
    expect(find.textContaining('2002 \u00b7 TV \u00b7 220 ep'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('watchlist-menu-anime-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();

    expect(watchlist.entries, isEmpty);
    expect(find.text('Watchlist is empty'), findsOneWidget);
  });
}
