import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/presentation/providers/anime_detail_providers.dart';

/// Regression for the 30-release pagination cap (fixed 2026-10-31): the
/// `_load` success path used `copyWith` without resetting `loadingInitial`
/// and `loadingMore`, so `loadMore` gated on a stuck `true` and page 2 was
/// never fetched.
class _PaginatedFakeRepository implements AnimePaheRepository {
  // Mirrors Fullmetal Alchemist (2003): 51 episodes, 30 per API page.
  static const int totalEpisodes = 51;
  static const int perPage = 30;

  final List<int> requestedPages = [];

  AnimeDetail _page(int page) {
    final lastPage = (totalEpisodes / perPage).ceil();
    final first = (page - 1) * perPage + 1;
    final last = totalEpisodes < page * perPage
        ? totalEpisodes
        : page * perPage;
    return AnimeDetail(
      anime: Anime(
        sessionId: 'anime-1',
        title: 'Fullmetal Alchemist',
        pageUrl: Uri.parse('https://animepahe.pw/anime/anime-1'),
      ),
      releases: [
        for (var number = first; number <= last; number++)
          AnimeRelease(
            number: number,
            sessionId: 'ep-$number',
            animeSessionId: 'anime-1',
            audio: AudioVariant.sub,
            playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-$number'),
          ),
      ],
      currentPage: page,
      lastPage: lastPage,
      totalEpisodes: totalEpisodes,
    );
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
    String? titleHint,
  }) async {
    requestedPages.add(page);
    return _page(page);
  }

  @override
  Future<Set<AudioVariant>> availableAudio(
    AnimeRelease release, {
    CancelToken? cancel,
  }) async {
    return {AudioVariant.sub, AudioVariant.dub};
  }

  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) {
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
}

void main() {
  test('loadInitial resets loadingInitial so later loads can run', () async {
    final repository = _PaginatedFakeRepository();
    final controller = AnimeDetailController(repository, 'anime-1');

    await controller.loadInitial();

    expect(controller.state.detail, isNotNull);
    expect(controller.state.detail!.releases, hasLength(30));
    expect(controller.state.loadingInitial, isFalse);
    expect(controller.state.loadingMore, isFalse);
    expect(repository.requestedPages, [1]);
  });

  test('loadMore appends page 2 past the 30-release API page', () async {
    final repository = _PaginatedFakeRepository();
    final controller = AnimeDetailController(repository, 'anime-1');
    await controller.loadInitial();

    await controller.loadMore();

    final detail = controller.state.detail!;
    expect(repository.requestedPages, [1, 2]);
    expect(detail.releases, hasLength(51));
    expect(detail.releases.last.number, 51);
    expect(detail.currentPage, 2);
    expect(detail.hasMorePages, isFalse);
    expect(controller.state.loadingMore, isFalse);
  });

  test('probed audio availability survives loadMore', () async {
    final repository = _PaginatedFakeRepository();
    final controller = AnimeDetailController(repository, 'anime-1');
    await controller.loadInitial();
    expect(controller.state.audioAvailability, {
      AudioVariant.sub,
      AudioVariant.dub,
    });

    await controller.loadMore();

    expect(controller.state.audioAvailability, {
      AudioVariant.sub,
      AudioVariant.dub,
    });
  });
}
