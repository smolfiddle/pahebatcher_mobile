import '../title_key.dart';
import 'anime.dart';

class WatchlistEntry {
  const WatchlistEntry({required this.anime, required this.addedAt});

  final Anime anime;
  final DateTime addedAt;

  String get titleKey => normalizeTitleKey(anime.title);

  /// Matches by session ID first (exact identity), then by normalized title
  /// as a fallback for legacy entries. Title-only matching collides for
  /// same-title series (audit finding).
  bool matches(Anime other) {
    if (anime.sessionId == other.sessionId) return true;
    return titleKey == normalizeTitleKey(other.title);
  }

  Map<String, dynamic> toJson() {
    return {
      'sessionId': anime.sessionId,
      'title': anime.title,
      'pageUrl': anime.pageUrl.toString(),
      'posterUrl': anime.posterUrl,
      'year': anime.year,
      'type': anime.type,
      'episodeCount': anime.episodeCount,
      'addedAt': addedAt.toIso8601String(),
    };
  }

  static WatchlistEntry? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final sessionId = value['sessionId'];
    final title = value['title'];
    final pageUrl = value['pageUrl'];
    if (sessionId is! String || title is! String || pageUrl is! String) {
      return null;
    }
    final uri = Uri.tryParse(pageUrl);
    if (uri == null) return null;
    final addedAt = DateTime.tryParse('${value['addedAt']}') ?? DateTime.now();
    return WatchlistEntry(
      anime: Anime(
        sessionId: sessionId,
        title: title,
        pageUrl: uri,
        posterUrl: value['posterUrl'] is String
            ? value['posterUrl'] as String
            : null,
        year: value['year'] is int ? value['year'] as int : null,
        type: value['type'] is String ? value['type'] as String : null,
        episodeCount: value['episodeCount'] is int
            ? value['episodeCount'] as int
            : null,
      ),
      addedAt: addedAt,
    );
  }
}
