import '../hosts.dart';
import '../title_key.dart';
import 'anime.dart';
import 'download_task.dart';

class DownloadSeriesGroup {
  const DownloadSeriesGroup({
    required this.key,
    required this.title,
    required this.tasks,
    this.posterUrl,
  });

  final String key;
  final String title;
  final String? posterUrl;
  final List<DownloadTask> tasks;

  /// The most recently updated task (swarm C1-24): every representative
  /// field derives from this one task so a group spanning rotated sessions
  /// never pairs the newest title with a stale session ID.
  DownloadTask get _representative =>
      tasks.reduce((a, b) => a.updatedAt.isAfter(b.updatedAt) ? a : b);

  String get animeSessionId => _representative.animeSessionId;

  /// Reconstructs an [Anime] from the representative (newest) task in this
  /// group so the series detail page can navigate to [AnimeDetailScreen].
  Anime get anime {
    final representative = _representative;
    return Anime(
      sessionId: representative.animeSessionId,
      title: representative.animeTitle,
      pageUrl: Uri.parse(
        kTargetUrl,
      ).replace(path: '/anime/${representative.animeSessionId}'),
      posterUrl: posterUrl ?? representative.posterUrl,
    );
  }

  int get completedCount =>
      tasks.where((task) => task.state == TaskState.completed).length;

  int get activeCount => tasks
      .where(
        (task) =>
            task.state == TaskState.queued ||
            task.state == TaskState.resolving ||
            task.state == TaskState.downloading ||
            task.state == TaskState.assembling,
      )
      .length;

  int get pausedCount =>
      tasks.where((task) => task.state == TaskState.paused).length;

  int get failedCount =>
      tasks.where((task) => task.state == TaskState.failed).length;

  int get totalSegments =>
      tasks.fold(0, (sum, task) => sum + task.totalSegments);

  int get completedSegments =>
      tasks.fold(0, (sum, task) => sum + task.completedSegments);

  /// Aggregate progress across every task, or null before any plan exists.
  double? get progress {
    if (totalSegments <= 0) return null;
    return completedSegments / totalSegments;
  }

  DateTime get latestCreatedAt => tasks
      .map((task) => task.createdAt)
      .reduce((a, b) => a.isAfter(b) ? a : b);
}

List<DownloadSeriesGroup> groupDownloadsBySeries(Iterable<DownloadTask> tasks) {
  final grouped = <String, List<DownloadTask>>{};
  for (final task in tasks) {
    final title = normalizeTitleKey(task.animeTitle);
    final key = title.isEmpty ? task.animeSessionId : title;
    grouped.putIfAbsent(key, () => []).add(task);
  }

  final groups = <DownloadSeriesGroup>[];
  for (final entry in grouped.entries) {
    final sorted = [...entry.value]
      ..sort((a, b) {
        final episode = a.episodeNumber.compareTo(b.episodeNumber);
        if (episode != 0) return episode;
        return a.audio.index.compareTo(b.audio.index);
      });
    final newest = sorted.reduce(
      (a, b) => a.updatedAt.isAfter(b.updatedAt) ? a : b,
    );
    final title = newest.animeTitle.trim();
    String? posterUrl;
    for (final task in sorted) {
      if (task.posterUrl != null && task.posterUrl!.isNotEmpty) {
        posterUrl = task.posterUrl;
        break;
      }
    }
    groups.add(
      DownloadSeriesGroup(
        key: entry.key,
        title: title.isEmpty ? 'Unknown series' : title,
        posterUrl: posterUrl,
        tasks: sorted,
      ),
    );
  }

  groups.sort((a, b) {
    final created = b.latestCreatedAt.compareTo(a.latestCreatedAt);
    if (created != 0) return created;
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  });
  return groups;
}
