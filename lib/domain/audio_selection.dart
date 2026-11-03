import 'models/anime.dart';
import 'models/audio_variant.dart';

/// The configured audio, unless the series does not offer it. In that case
/// SUB wins when present, then the first known variant.
AudioVariant preferredAudio(
  AudioVariant configured,
  Set<AudioVariant> available,
) {
  if (available.isEmpty || available.contains(configured)) return configured;
  if (available.contains(AudioVariant.sub)) return AudioVariant.sub;
  return available.first;
}

/// One release per episode at [audio].
///
/// The release feed can list a single language even when the play page (and
/// therefore the series) exposes both — the live 2026-11-03 case that made
/// batch downloads silently default to DUB. When [available] says the
/// requested audio exists, keep the episode's play URL and ask the resolver
/// for that audio; the resolver fails honestly if this episode is the
/// exception. Otherwise keep the only release the feed knows about.
List<AnimeRelease> oneReleasePerEpisode(
  List<AnimeRelease> releases,
  AudioVariant audio,
  Set<AudioVariant> available,
) {
  final byNumber = <int, List<AnimeRelease>>{};
  for (final release in releases) {
    byNumber.putIfAbsent(release.number, () => []).add(release);
  }
  final numbers = byNumber.keys.toList()..sort();
  final selected = <AnimeRelease>[];
  for (final number in numbers) {
    final candidates = byNumber[number]!;
    AnimeRelease? match;
    for (final release in candidates) {
      if (release.audio == audio) {
        match = release;
        break;
      }
    }
    if (match != null) {
      selected.add(match);
      continue;
    }
    final fallback = candidates.first;
    selected.add(
      available.contains(audio) ? fallback.copyWith(audio: audio) : fallback,
    );
  }
  return selected;
}
