import 'anime.dart';

class WatchlistEntry {
  const WatchlistEntry({required this.anime, required this.addedAt});

  final Anime anime;
  final DateTime addedAt;

  String get titleKey => anime.title.trim().toLowerCase();

  bool matches(Anime other) => titleKey == other.title.trim().toLowerCase();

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
