import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/watchlist_repository.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/watchlist_entry.dart';

final Anime _anime = Anime(
  sessionId: 'anime-1',
  title: 'Naruto',
  pageUrl: Uri.parse('https://animepahe.pw/anime/anime-1'),
  posterUrl: 'https://animepahe.pw/poster.jpg',
  year: 2002,
  type: 'TV',
  episodeCount: 220,
);

void main() {
  late Directory root;
  late WatchlistRepository repository;
  late List<String> logs;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('watchlist_repository');
    logs = [];
    repository = WatchlistRepository(
      directoryProvider: () async => root,
      log: logs.add,
    );
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('missing file yields an empty watchlist', () async {
    expect(await repository.load(), isEmpty);
  });

  test('save then load roundtrips entries', () async {
    final addedAt = DateTime.parse('2026-10-20T12:34:56Z');
    await repository.save([WatchlistEntry(anime: _anime, addedAt: addedAt)]);

    final loaded = await repository.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.anime.sessionId, 'anime-1');
    expect(loaded.single.anime.title, 'Naruto');
    expect(loaded.single.anime.pageUrl.toString(), _anime.pageUrl.toString());
    expect(loaded.single.anime.posterUrl, _anime.posterUrl);
    expect(loaded.single.anime.year, 2002);
    expect(loaded.single.anime.type, 'TV');
    expect(loaded.single.anime.episodeCount, 220);
    expect(loaded.single.addedAt, addedAt);
  });

  test('save leaves no temporary file behind', () async {
    await repository.save([
      WatchlistEntry(anime: _anime, addedAt: DateTime.now()),
    ]);
    final entries = root.listSync().map((entity) => entity.path).toList();
    expect(entries.where((path) => path.endsWith('.tmp')), isEmpty);
  });

  test('corrupt file yields an empty list and logs', () async {
    final file = await repository.watchlistFile();
    await file.writeAsString('{not json');
    expect(await repository.load(), isEmpty);
    expect(logs, isNotEmpty);
  });

  test(
    'corrupt file is quarantined to .corrupt before any overwrite',
    () async {
      final file = await repository.watchlistFile();
      await file.writeAsString('{not json');
      expect(await repository.load(), isEmpty);
      final backup = File('${file.path}.corrupt');
      expect(await backup.exists(), isTrue);
      expect(await backup.readAsString(), '{not json');
    },
  );

  test('title fallback matching is legacy-only (A4-05)', () {
    final other = Anime(
      sessionId: 'anime-2',
      title: 'Naruto',
      pageUrl: Uri.parse('https://animepahe.pw/anime/anime-2'),
    );
    final modern = WatchlistEntry(anime: _anime, addedAt: DateTime(2026));
    final legacy = WatchlistEntry(
      anime: _anime,
      addedAt: DateTime(2026),
      titleMatchFallback: true,
    );
    expect(modern.matches(other), isFalse);
    expect(legacy.matches(other), isTrue);
    expect(modern.matches(_anime), isTrue);
  });

  test('v2 envelope roundtrips check settings and history', () async {
    final entry = WatchlistEntry(
      anime: _anime,
      addedAt: DateTime.parse('2026-10-20T12:34:56Z'),
      check: const WatchlistCheckSettings(autoDownload: true, hlsWorkers: 3),
      lastCheckedAt: DateTime.parse('2026-12-01T00:00:00Z'),
      downloadedEpisodeNumbers: const {1, 3},
    );
    await repository.save([entry]);

    final raw = await (await repository.watchlistFile()).readAsString();
    expect(raw, contains('"schemaVersion":2'));

    final loaded = await repository.load();
    expect(loaded.single.check.autoDownload, isTrue);
    expect(loaded.single.check.hlsWorkers, 3);
    expect(loaded.single.lastCheckedAt, DateTime.parse('2026-12-01T00:00:00Z'));
    expect(loaded.single.downloadedEpisodeNumbers, {1, 3});
  });

  test('legacy v1 array migrates with autoDownload off', () async {
    final file = await repository.watchlistFile();
    await file.writeAsString(
      '[{"sessionId":"anime-1","title":"Naruto",'
      '"pageUrl":"https://animepahe.pw/anime/anime-1",'
      '"addedAt":"2026-10-20T12:34:56Z"}]',
    );

    final loaded = await repository.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.check.autoDownload, isFalse);
    expect(loaded.single.downloadedEpisodeNumbers, isEmpty);
    expect(loaded.single.lastCheckedAt, isNull);
  });

  test('invalid entries are skipped', () async {
    final file = await repository.watchlistFile();
    await file.writeAsString(
      '[{"sessionId":"anime-1"},'
      '{"sessionId":"anime-2","title":"Bleach",'
      '"pageUrl":"https://animepahe.pw/anime/anime-2",'
      '"addedAt":"2026-10-20T12:34:56Z"}]',
    );

    final loaded = await repository.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.anime.title, 'Bleach');
  });
}
