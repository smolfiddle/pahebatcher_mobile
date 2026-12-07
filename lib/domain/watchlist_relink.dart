import 'models/anime.dart';
import 'title_key.dart';

/// Shared relink lookup (swarm A4-03): ONE implementation used by both the
/// watchlist controller's manual relink and the check service's auto-relink,
/// instead of two copies with divergent guards that drifted apart.
enum RelinkLookup { found, notFound, ambiguous, unknownTitle }

/// Placeholder/"404" titles carry no searchable name.
bool isPlaceholderWatchlistTitle(String title) {
  final low = title.toLowerCase();
  return low.contains('404') ||
      low.contains('oops') ||
      low.contains('not found');
}

/// Finds the single same-title replacement session for [anime] among search
/// [results]. Exactly one normalized-title match is required; zero is
/// notFound, several is ambiguous (never guess between same-title series).
(Anime?, RelinkLookup) lookupRelinkCandidate(List<Anime> results, Anime anime) {
  final title = anime.title.trim();
  if (title.isEmpty ||
      title == anime.sessionId ||
      isPlaceholderWatchlistTitle(title)) {
    return (null, RelinkLookup.unknownTitle);
  }
  final normalized = normalizeTitleKey(title);
  final candidates = results
      .where(
        (result) =>
            result.sessionId != anime.sessionId &&
            normalizeTitleKey(result.title) == normalized,
      )
      .toList();
  return switch (candidates.length) {
    1 => (candidates.first, RelinkLookup.found),
    0 => (null, RelinkLookup.notFound),
    _ => (null, RelinkLookup.ambiguous),
  };
}
