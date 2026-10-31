/// Single title-normalization contract (P6.5 ARCH-06): grouping, watchlist
/// matching, relinking and dub-session discovery must agree on when two
/// titles name the same series. Previously re-implemented four times with
/// divergent semantics.
String normalizeTitleKey(String title) {
  return title
      .toLowerCase()
      .replaceAll(RegExp(r'[^\w\s]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
