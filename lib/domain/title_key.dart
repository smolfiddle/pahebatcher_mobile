/// Single title-normalization contract (P6.5 ARCH-06): grouping, watchlist
/// matching, relinking and dub-session discovery must agree on when two
/// titles name the same series. Previously re-implemented four times with
/// divergent semantics.
/// Filesystem-safe series title for library folders, dedupe identity and
/// poster lookup (swarm A4-04): ONE sanitizer for all three. Previously the
/// repository, the poster resolver and the grouping code each had a variant
/// (different punctuation handling, truncation, sentinel), so the same
/// title could group, dedupe and miss its poster under different keys.
String sanitizeForPath(String title) {
  final cleaned = title.replaceAll(RegExp(r'[^\w\s.-]'), '').trim();
  final collapsed = cleaned.replaceAll(RegExp(r'\s+'), ' ');
  return collapsed.isEmpty ? 'Unknown Anime' : collapsed;
}

String normalizeTitleKey(String title) {
  return title
      .toLowerCase()
      .replaceAll(RegExp(r'[^\w\s]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Identity of one watched episode (2026-12-10): normalized series title +
/// episode number. Deliberately audio/edition/session independent — sessions
/// rotate on re-upload and "watched E5" is true regardless of SUB/DUB, the
/// same audio-agnostic choice as watchlist downloaded-history. `|` cannot
/// appear in a normalized title key, so it is a safe separator.
String watchedEpisodeKey(String title, int episodeNumber) {
  final series = normalizeTitleKey(title);
  return '${series.isEmpty ? 'unknown' : series}|$episodeNumber';
}

/// Whether [title] episode [episodeNumber] is in a watched-key set.
bool isWatchedEpisode(Set<String> watched, String title, int episodeNumber) =>
    watched.contains(watchedEpisodeKey(title, episodeNumber));
