import 'models/anime.dart';

/// Result of planning one watchlist check (port spec §6).
class WatchlistCheckPlan {
  const WatchlistCheckPlan({
    this.download = const <AnimeRelease>[],
    this.alreadyDownloaded = const <int>[],
    this.skippedDeleted = const <int>[],
  });

  /// Releases that need to be enqueued.
  final List<AnimeRelease> download;

  /// Numbers already present on disk / in a completed task; backfill history.
  final List<int> alreadyDownloaded;

  /// Numbers in history whose file is gone; sticky skip, never re-queue.
  final List<int> skippedDeleted;
}

/// Pure planner: no I/O. [existingNumbers] are episode numbers with a
/// completed task or a published file. History wins over disk (D2/D3): a
/// remembered episode is skipped even when its folder disappeared.
WatchlistCheckPlan planWatchlistCheck({
  required List<AnimeRelease> releases,
  required Set<int> downloadedNumbers,
  required Set<int> existingNumbers,
}) {
  final download = <AnimeRelease>[];
  final already = <int>[];
  final skipped = <int>[];
  final seen = <int>{};
  for (final release in releases) {
    if (!seen.add(release.number)) continue;
    if (downloadedNumbers.contains(release.number)) {
      skipped.add(release.number);
    } else if (existingNumbers.contains(release.number)) {
      already.add(release.number);
    } else {
      download.add(release);
    }
  }
  return WatchlistCheckPlan(
    download: download,
    alreadyDownloaded: already,
    skippedDeleted: skipped,
  );
}
