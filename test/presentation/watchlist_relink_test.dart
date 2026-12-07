import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/data/repositories/watchlist_repository.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/domain/models/watchlist_entry.dart';
import 'package:pahebatcher/presentation/providers/watchlist_providers.dart';

class FakeAnimePaheRepository implements AnimePaheRepository {
  FakeAnimePaheRepository({this.searchResults = const []});

  List<Anime> searchResults;
  int searchCalls = 0;

  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) async {
    searchCalls++;
    return searchResults;
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
    String? titleHint,
  }) {
    throw UnimplementedError();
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

class MemoryWatchlistRepository extends WatchlistRepository {
  MemoryWatchlistRepository()
    : super(directoryProvider: () async => Directory.systemTemp);

  List<WatchlistEntry> saved = [];

  @override
  Future<List<WatchlistEntry>> load() async => saved;

  @override
  Future<void> save(List<WatchlistEntry> entries) async {
    saved = entries;
  }

  @override
  Future<List<WatchlistEntry>> update(
    List<WatchlistEntry> Function(List<WatchlistEntry> current) transform,
  ) async {
    saved = transform(saved);
    return saved;
  }
}

void main() {
  late MemoryWatchlistRepository repository;
  late FakeAnimePaheRepository animePahe;

  Anime anime({String sessionId = 'old-session', String title = 'Naruto'}) {
    return Anime(
      sessionId: sessionId,
      title: title,
      pageUrl: Uri.parse('https://animepahe.pw/anime/$sessionId'),
    );
  }

  WatchlistEntry entry(Anime a) {
    return WatchlistEntry(anime: a, addedAt: DateTime.utc(2026, 10, 21));
  }

  setUp(() {
    repository = MemoryWatchlistRepository();
    animePahe = FakeAnimePaheRepository();
  });

  WatchlistController makeController() {
    return WatchlistController(repository, animePahe);
  }

  test('relink updates session when exactly one match found', () async {
    final old = anime();
    repository.saved = [entry(old)];
    animePahe.searchResults = [
      anime(sessionId: 'new-session', title: 'Naruto'),
    ];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.relinked);
    expect(result.newSessionId, 'new-session');
    expect(repository.saved.single.anime.sessionId, 'new-session');
    expect(animePahe.searchCalls, 1);
  });

  test('relink excludes old session from candidates', () async {
    final old = anime();
    repository.saved = [entry(old)];
    animePahe.searchResults = [
      old,
      anime(sessionId: 'new-session', title: 'Naruto'),
    ];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.relinked);
    expect(result.newSessionId, 'new-session');
  });

  test('relink returns notFound when no match', () async {
    final old = anime();
    repository.saved = [entry(old)];
    animePahe.searchResults = [];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.notFound);
    expect(repository.saved.single.anime.sessionId, 'old-session');
  });

  test('relink returns ambiguous when multiple matches', () async {
    final old = anime();
    repository.saved = [entry(old)];
    animePahe.searchResults = [
      anime(sessionId: 's1', title: 'Naruto'),
      anime(sessionId: 's2', title: 'Naruto'),
    ];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.ambiguous);
    expect(repository.saved.single.anime.sessionId, 'old-session');
  });

  test('relink matches by normalized title', () async {
    final old = anime(title: 'Naruto: Shippuden');
    repository.saved = [entry(old)];
    animePahe.searchResults = [
      anime(sessionId: 's1', title: 'Naruto: Shippuden'),
      anime(sessionId: 's2', title: 'Naruto'),
    ];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.relinked);
    expect(result.newSessionId, 's1');
  });

  test('relink returns unknownTitle for placeholder title', () async {
    final old = anime(sessionId: 'old-session', title: 'old-session');
    repository.saved = [entry(old)];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.unknownTitle);
    expect(animePahe.searchCalls, 0);
  });

  test('relink returns unknownTitle for 404 title', () async {
    final old = anime(sessionId: 'old-session', title: '404 Not Found');
    repository.saved = [entry(old)];

    final controller = makeController();
    final result = await controller.relink(old);

    expect(result.status, RelinkStatus.unknownTitle);
    expect(animePahe.searchCalls, 0);
  });

  test('relink preserves addedAt on updated entry', () async {
    final addedAt = DateTime.utc(2026, 1, 1);
    final old = anime();
    repository.saved = [WatchlistEntry(anime: old, addedAt: addedAt)];
    animePahe.searchResults = [
      anime(sessionId: 'new-session', title: 'Naruto'),
    ];

    final controller = makeController();
    await controller.relink(old);

    expect(repository.saved.single.addedAt, addedAt);
  });
}
