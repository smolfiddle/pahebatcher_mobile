import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/presentation/providers/anime_detail_providers.dart';

void main() {
  AnimeRelease release(int number, AudioVariant audio, String session) {
    return AnimeRelease(
      number: number,
      sessionId: session,
      animeSessionId: 'anime-1',
      audio: audio,
      playUrl: Uri.parse('https://animepahe.pw/play/anime-1/$session'),
    );
  }

  AnimeDetail detail(List<AnimeRelease> releases) {
    return AnimeDetail(
      anime: Anime(
        sessionId: 'anime-1',
        title: 'Test',
        pageUrl: Uri.parse('https://animepahe.pw/anime/anime-1'),
      ),
      releases: releases,
      currentPage: 1,
      lastPage: 1,
      totalEpisodes: 12,
    );
  }

  test('lists one row per episode and prefers SUB when merged', () {
    final state = AnimeDetailState(
      detail: detail([
        release(2, AudioVariant.dub, 'ep-2-dub'),
        release(1, AudioVariant.dub, 'ep-1-dub'),
        release(2, AudioVariant.sub, 'ep-2-sub'),
        release(1, AudioVariant.sub, 'ep-1-sub'),
      ]),
    );

    final visible = state.visibleReleases;

    expect(visible.map((r) => r.number), [1, 2]);
    expect(visible.map((r) => r.audio), [AudioVariant.sub, AudioVariant.sub]);
  });

  test('ascending default starts at episode 1 and toggle reverses', () {
    final state = AnimeDetailState(
      detail: detail([
        release(2, AudioVariant.sub, 'ep-2-sub'),
        release(1, AudioVariant.sub, 'ep-1-sub'),
      ]),
    );

    expect(state.visibleReleases.first.number, 1);
    final descending = state.copyWith(ascending: false);
    expect(descending.visibleReleases.first.number, 2);
  });

  test('header audio falls back to release audio without a probe', () {
    final state = AnimeDetailState(
      detail: detail([
        release(1, AudioVariant.sub, 'ep-1-sub'),
        release(1, AudioVariant.dub, 'ep-1-dub'),
      ]),
    );

    expect(state.availableAudio, [AudioVariant.sub, AudioVariant.dub]);

    final probed = state.copyWith(
      audioAvailability: {AudioVariant.dub, AudioVariant.sub},
    );
    expect(probed.availableAudio, [AudioVariant.sub, AudioVariant.dub]);
  });
}
