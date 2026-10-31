import 'audio_variant.dart';

class Anime {
  const Anime({
    required this.sessionId,
    required this.title,
    required this.pageUrl,
    this.posterUrl,
    this.year,
    this.type,
    this.episodeCount,
  });

  final String sessionId;
  final String title;
  final Uri pageUrl;
  final String? posterUrl;
  final int? year;
  final String? type;
  final int? episodeCount;
}

class AnimeRelease {
  const AnimeRelease({
    required this.number,
    required this.sessionId,
    required this.animeSessionId,
    required this.audio,
    required this.playUrl,
    this.title,
    this.fansub,
    this.snapshotUrl,
    this.edition,
  });

  final int number;
  final String sessionId;
  final String animeSessionId;
  final AudioVariant audio;
  final Uri playUrl;
  final String? title;
  final String? fansub;
  final String? snapshotUrl;

  /// Release edition from the live API (`edition`, e.g. a TV/BD re-release
  /// tag). Empty on most series; when present it participates in the content
  /// identity so two editions of one episode do not collide (P6.5 ARCH-05).
  final String? edition;

  AnimeRelease copyWith({AudioVariant? audio}) {
    return AnimeRelease(
      number: number,
      sessionId: sessionId,
      animeSessionId: animeSessionId,
      audio: audio ?? this.audio,
      playUrl: playUrl,
      title: title,
      fansub: fansub,
      snapshotUrl: snapshotUrl,
      edition: edition,
    );
  }
}

class AnimeDetail {
  const AnimeDetail({
    required this.anime,
    required this.releases,
    required this.currentPage,
    required this.lastPage,
    required this.totalEpisodes,
  });

  final Anime anime;
  final List<AnimeRelease> releases;
  final int currentPage;
  final int lastPage;
  final int totalEpisodes;

  bool get hasMorePages => currentPage < lastPage;

  List<int> get episodeNumbers {
    final numbers = releases.map((release) => release.number).toSet().toList()
      ..sort();
    return numbers;
  }

  List<AudioVariant> get availableAudio {
    final variants = releases.map((release) => release.audio).toSet().toList();
    variants.sort((a, b) => a.index.compareTo(b.index));
    return variants;
  }

  AnimeDetail appendPage(AnimeDetail next) {
    return AnimeDetail(
      anime: anime,
      releases: [...releases, ...next.releases],
      currentPage: next.currentPage,
      lastPage: next.lastPage,
      totalEpisodes: next.totalEpisodes,
    );
  }
}
