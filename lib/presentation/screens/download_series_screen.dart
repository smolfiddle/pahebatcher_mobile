import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/download_repository.dart';
import '../../domain/models/download_series_group.dart';
import '../../domain/models/download_task.dart';
import '../../domain/title_key.dart';
import '../providers/download_providers.dart';
import '../providers/watched_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/app_feedback.dart';
import '../widgets/auto_retry_failed.dart';
import '../widgets/error_view.dart';
import '../widgets/task_helpers.dart';

/// Whether a failure message indicates a Cloudflare/browser-check problem
/// the user can remediate from the Downloads tab.
bool _needsClearance(String? message) {
  if (message == null) return false;
  final text = message.toLowerCase();
  return text.contains('challenge') ||
      text.contains('browser check') ||
      text.contains('cloudflare') ||
      text.contains('403');
}

/// Local-only series detail page for downloads. Shows episodes from the
/// download tasks without fetching from AnimePahe. Watches [downloadsProvider]
/// so delete/pause/resume actions update the UI immediately.
class DownloadSeriesScreen extends ConsumerWidget {
  const DownloadSeriesScreen({super.key, required this.group});

  final DownloadSeriesGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final downloads = ref.watch(downloadsProvider);
    final tasks = downloads.valueOrNull ?? const <DownloadTask>[];
    // Re-lookup by animeSessionId so live updates replace the stale snapshot.
    final groupTitleKey = normalizeTitleKey(group.title);
    final current = groupDownloadsBySeries(
      tasks.where((t) => normalizeTitleKey(t.animeTitle) == groupTitleKey),
    );
    final live = current.isNotEmpty ? current.first : group;
    final episodes = live.tasks.toList()
      ..sort((a, b) {
        final ep = a.episodeNumber.compareTo(b.episodeNumber);
        if (ep != 0) return ep;
        return a.audio.index.compareTo(b.audio.index);
      });
    final watchedSet = ref.watch(watchedProvider);
    final watchedCount = episodes
        .where((t) => isWatchedEpisode(watchedSet, live.title, t.episodeNumber))
        .length;

    return Scaffold(
      appBar: AppBar(
        title: Text(live.title, maxLines: 1),
        actions: [
          if (live.activeCount > 0 ||
              live.pausedCount > 0 ||
              live.failedCount > 0)
            PopupMenuButton<_SeriesAction>(
              key: const ValueKey('series-queue-menu'),
              tooltip: 'Series actions',
              onSelected: (action) async {
                try {
                  final repository = await ref.read(
                    downloadRepositoryProvider.future,
                  );
                  final ids = episodes.map((task) => task.taskId).toList();
                  final message = switch (action) {
                    _SeriesAction.pauseAll => 'Series downloads paused',
                    _SeriesAction.resumeAll => 'Series downloads resumed',
                    _SeriesAction.retryFailed => 'Failed episodes re-queued',
                  };
                  switch (action) {
                    case _SeriesAction.pauseAll:
                      await repository.pauseMany(ids);
                    case _SeriesAction.resumeAll:
                      await repository.resumeMany(ids);
                    case _SeriesAction.retryFailed:
                      await repository.retryMany(ids);
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(message)));
                  }
                } on Object catch (error) {
                  if (context.mounted) {
                    showAppSnackBar(
                      context,
                      'Series action failed: ${friendlyErrorMessage(error)}',
                    );
                  }
                }
              },
              itemBuilder: (context) => [
                if (live.activeCount > 0)
                  const PopupMenuItem(
                    value: _SeriesAction.pauseAll,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.pause),
                      title: Text('Pause all'),
                    ),
                  ),
                if (live.pausedCount > 0)
                  const PopupMenuItem(
                    value: _SeriesAction.resumeAll,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.play_arrow),
                      title: Text('Resume all'),
                    ),
                  ),
                if (live.failedCount > 0)
                  const PopupMenuItem(
                    value: _SeriesAction.retryFailed,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.refresh),
                      title: Text('Retry failed'),
                    ),
                  ),
              ],
            ),
        ],
      ),
      // Lazy builder (swarm D3-09): the eager children list rebuilt and
      // constructed every tile on every 1 Hz progress emission.
      body: ListView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: episodes.length + 3,
        itemBuilder: (context, index) {
          switch (index) {
            case 0:
              return AutoRetryFailed(animeTitle: live.title);
            case 1:
              return _Header(group: live, watchedCount: watchedCount);
            case 2:
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Row(
                  children: [
                    Text(
                      '${episodes.length} '
                      '${episodes.length == 1 ? 'episode' : 'episodes'}',
                      style: theme.textTheme.titleSmall,
                    ),
                    const Spacer(),
                    if (live.failedCount > 0)
                      Text(
                        '${live.failedCount} failed',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                  ],
                ),
              );
            default:
              return _EpisodeTile(task: episodes[index - 3]);
          }
        },
      ),
    );
  }
}

enum _SeriesAction { pauseAll, resumeAll, retryFailed }

class _Header extends StatelessWidget {
  const _Header({required this.group, this.watchedCount = 0});

  final DownloadSeriesGroup group;
  final int watchedCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = group.progress;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 80,
              height: 112,
              child: AnimePoster(url: group.posterUrl, title: group.title),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  group.title,
                  style: theme.textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (group.completedCount > 0)
                      '${group.completedCount} done',
                    if (watchedCount > 0) '$watchedCount watched',
                    if (group.activeCount > 0) '${group.activeCount} active',
                    if (group.pausedCount > 0) '${group.pausedCount} paused',
                    if (group.failedCount > 0) '${group.failedCount} failed',
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (progress != null) ...[
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${group.completedSegments}/${group.totalSegments} segments',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EpisodeTile extends ConsumerWidget {
  const _EpisodeTile({required this.task});

  final DownloadTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final progress = task.totalSegments > 0
        ? task.completedSegments / task.totalSegments
        : null;
    final detailLine = [
      task.qualityLabel,
      if (task.totalSegments > 0)
        '${task.completedSegments}/${task.totalSegments} segments',
    ].join(' · ');
    final playablePath = task.state == TaskState.completed
        ? task.outputPath?.toString()
        : null;
    final watched = ref.watch(
      watchedEpisodeProvider(
        watchedEpisodeKey(task.animeTitle, task.episodeNumber),
      ),
    );

    return ListTile(
      key: ValueKey('download-episode-${task.taskId}'),
      onTap: playablePath == null ? null : () => _play(context, ref),
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: task.state == TaskState.failed
            ? theme.colorScheme.errorContainer
            : theme.colorScheme.primaryContainer,
        child: Text(
          '${task.episodeNumber}',
          style: theme.textTheme.labelMedium?.copyWith(
            color: task.state == TaskState.failed
                ? theme.colorScheme.onErrorContainer
                : theme.colorScheme.onPrimaryContainer,
          ),
        ),
      ),
      title: Text(
        'E${task.episodeNumber.toString().padLeft(3, '0')} · '
        '${task.audio.name.toUpperCase()}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: watched
            ? theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              )
            : null,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 3),
          Text(
            '${taskStateLabel(task.state)}${watched ? ' · Watched' : ''} · $detailLine',
            style: theme.textTheme.bodySmall,
          ),
          if (progress != null &&
              task.state != TaskState.completed &&
              task.state != TaskState.failed) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: progress, minHeight: 5),
            ),
          ],
          if (task.lastError != null) ...[
            const SizedBox(height: 4),
            Text(
              task.lastError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
            if (_needsClearance(task.lastError)) ...[
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('solve-check-${task.taskId}'),
                  onPressed: () async {
                    final solved = await launchChallengeFlow(context);
                    if (solved && context.mounted) {
                      await _withRepository(
                        context,
                        ref,
                        (r) => r.retryMany([task.taskId]),
                      );
                    }
                  },
                  icon: const Icon(Icons.shield_outlined, size: 16),
                  label: const Text('Solve browser check'),
                ),
              ),
            ],
          ],
        ],
      ),
      isThreeLine: task.lastError != null || progress != null,
      trailing: _actions(context, ref, watched),
    );
  }

  Future<void> _play(BuildContext context, WidgetRef ref) async {
    final path = task.outputPath?.toString();
    if (path == null) return;
    final opened = await playDownloadedFile(context, ref, path);
    if (opened) {
      await ref
          .read(watchedProvider.notifier)
          .markWatchedQuietly(task.animeTitle, task.episodeNumber);
    }
  }

  Widget? _actions(BuildContext context, WidgetRef ref, bool watched) {
    final primary = switch (task.state) {
      TaskState.paused => IconButton(
        tooltip: 'Resume',
        icon: const Icon(Icons.play_arrow),
        onPressed: () =>
            _withRepository(context, ref, (r) => r.resume(task.taskId)),
      ),
      TaskState.failed => IconButton(
        tooltip: 'Retry',
        icon: const Icon(Icons.refresh),
        onPressed: () =>
            _withRepository(context, ref, (r) => r.retryMany([task.taskId])),
      ),
      TaskState.completed => IconButton(
        tooltip: 'Play',
        icon: const Icon(Icons.play_arrow),
        onPressed: () => _play(context, ref),
      ),
      TaskState.cancelled => null,
      _ when task.isResumable => IconButton(
        tooltip: 'Pause',
        icon: const Icon(Icons.pause),
        onPressed: () =>
            _withRepository(context, ref, (r) => r.pause(task.taskId)),
      ),
      _ => null,
    };
    final canCancel =
        task.state == TaskState.failed ||
        task.state == TaskState.paused ||
        task.isRunnable;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: ValueKey('download-watched-${task.taskId}'),
          tooltip: watched ? 'Mark unwatched' : 'Mark watched',
          icon: Icon(watched ? Icons.visibility : Icons.visibility_outlined),
          onPressed: () async {
            try {
              await ref
                  .read(watchedProvider.notifier)
                  .toggle(task.animeTitle, task.episodeNumber);
            } on Object catch (error) {
              if (context.mounted) {
                showAppSnackBar(
                  context,
                  'Watched update failed: ${friendlyErrorMessage(error)}',
                );
              }
            }
          },
        ),
        ?primary,
        if (task.state == TaskState.completed)
          IconButton(
            tooltip: 'Delete file',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(context, ref),
          ),
        if (canCancel)
          PopupMenuButton<String>(
            key: ValueKey('episode-menu-${task.taskId}'),
            tooltip: 'Episode actions',
            onSelected: (value) {
              if (value == 'cancel') _cancel(context, ref);
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'cancel',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.close),
                  title: Text('Cancel download'),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Cancel E${task.episodeNumber}?',
      content:
          'The queued or partial download is removed. Completed files are '
          'not affected.',
      confirmLabel: 'Cancel download',
      destructive: true,
    );
    if (confirmed && context.mounted) {
      await _withRepository(context, ref, (r) => r.cancel(task.taskId));
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete E${task.episodeNumber}?',
      content: 'The downloaded file is removed from the device.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (confirmed && context.mounted) {
      await _withRepository(context, ref, (r) => r.delete(task.taskId));
    }
  }

  Future<void> _withRepository(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function(DownloadRepository r) action,
  ) async {
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      await action(repository);
    } on Object catch (error) {
      if (context.mounted) {
        showAppSnackBar(
          context,
          'Action failed: ${friendlyErrorMessage(error)}',
        );
      }
    }
  }
}
