import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/audio_selection.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';

void main() {
  AnimeRelease release(int number, AudioVariant audio, {String? session}) {
    return AnimeRelease(
      number: number,
      sessionId: session ?? 'ep-$number-${audio.name}',
      animeSessionId: 'anime-1',
      audio: audio,
      playUrl: Uri.parse(
        'https://animepahe.pw/play/anime-1/ep-$number-${audio.name}',
      ),
    );
  }

  group('preferredAudio', () {
    test('keeps the configured audio when available', () {
      expect(
        preferredAudio(AudioVariant.sub, {AudioVariant.sub, AudioVariant.dub}),
        AudioVariant.sub,
      );
      expect(
        preferredAudio(AudioVariant.dub, {AudioVariant.sub, AudioVariant.dub}),
        AudioVariant.dub,
      );
    });

    test('falls back to SUB, then the first known variant', () {
      expect(
        preferredAudio(AudioVariant.dub, {AudioVariant.sub}),
        AudioVariant.sub,
      );
      expect(
        preferredAudio(AudioVariant.sub, {AudioVariant.dub}),
        AudioVariant.dub,
      );
      expect(preferredAudio(AudioVariant.sub, {}), AudioVariant.sub);
    });
  });

  group('oneReleasePerEpisode', () {
    test('forces the requested audio when the series offers it', () {
      // Live 2026-11-03: the release feed listed only DUB, the play page had
      // SUB too. The batch must keep the play URL but request SUB.
      final releases = oneReleasePerEpisode(
        [release(1, AudioVariant.dub)],
        AudioVariant.sub,
        {AudioVariant.sub, AudioVariant.dub},
      );

      expect(releases, hasLength(1));
      expect(releases.single.audio, AudioVariant.sub);
      expect(
        releases.single.playUrl.toString(),
        'https://animepahe.pw/play/anime-1/ep-1-dub',
      );
    });

    test('prefers the feed release that already has the audio', () {
      final sub = release(1, AudioVariant.sub, session: 'sub-ep');
      final dub = release(1, AudioVariant.dub, session: 'dub-ep');
      final releases = oneReleasePerEpisode(
        [dub, sub],
        AudioVariant.sub,
        {AudioVariant.sub, AudioVariant.dub},
      );

      expect(releases.single.sessionId, 'sub-ep');
      expect(releases.single.audio, AudioVariant.sub);
    });

    test('keeps the only known variant when the series lacks the audio', () {
      final releases = oneReleasePerEpisode(
        [release(1, AudioVariant.dub)],
        AudioVariant.sub,
        {AudioVariant.dub},
      );

      expect(releases.single.audio, AudioVariant.dub);
    });

    test('returns exactly one release per episode number', () {
      final releases = oneReleasePerEpisode(
        [
          release(1, AudioVariant.sub),
          release(1, AudioVariant.dub),
          release(2, AudioVariant.sub),
          release(2, AudioVariant.dub),
        ],
        AudioVariant.sub,
        {AudioVariant.sub, AudioVariant.dub},
      );

      expect(releases.map((release) => release.number), [1, 2]);
      expect(
        releases.every((release) => release.audio == AudioVariant.sub),
        isTrue,
      );
    });
  });
}
