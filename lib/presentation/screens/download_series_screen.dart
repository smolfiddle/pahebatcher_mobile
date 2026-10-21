import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/download_repository.dart';
import '../../domain/models/download_series_group.dart';
import '../../domain/models/download_task.dart';
import '../providers/download_providers.dart';
import '../widgets/anime_poster.dart';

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
    final current = groupDownloadsBySeries(
      tasks.where((t) => t.animeSessionId == group.animeSessionId),
    );
    final live = current.isNotEmpty ? current.first : group;
    final episodes = live.tasks.toList()
      ..sort((a, b) {
        final ep = a.episodeNumber.compareTo(b.episodeNumber);
        if (ep != 0) return ep;
        return a.audio.index.compareTo(b.audio.index);
      });

    return Scaffold(
      appBar: AppBar(title: Text(live.title, maxLines: 1)),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          _Header(group: live),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              '${episodes.length} episodes',
              style: theme.textTheme.titleSmall,
            ),
          ),
          for (final task in episodes)
            _EpisodeTile(task: task),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.group});

  final DownloadSeriesGroup group;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                    if (group.activeCount > 0)
                      '${group.activeCount} active',
                    if (group.pausedCount > 0)
                      '${group.pausedCount} paused',
                    if (group.failedCount > 0)
                      '${group.failedCount} failed',
                  ].join(' \u00b7 '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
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
    final subtitle = [
      _stateLabel(task.state),
      task.qualityLabel,
      if (task.totalSegments > 0)
        '${task.completedSegments}/${task.totalSegments} segments',
      if (task.lastError != null) task.lastError!,
    ].join(' \u00b7 ');
    final playablePath = task.state == TaskState.completed
        ? task.outputPath?.toString()
        : null;

    return ListTile(
      key: ValueKey('download-episode-${task.taskId}'),
      onTap: playablePath == null
          ? null
          : () => _play(context, ref, playablePath),
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: theme.colorScheme.primaryContainer,
        child: Text(
          '${task.episodeNumber}',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onPrimaryContainer,
          ),
        ),
      ),
      title: Text(
        'E${task.episodeNumber.toString().padLeft(3, '0')} \u00b7 '
        '${task.audio.name.toUpperCase()}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 4),
          if (progress != null && !task.isTerminal) ...[
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 4),
          ],
          Text(subtitle, style: theme.textTheme.bodySmall),
        ],
      ),
      isThreeLine: progress != null && !task.isTerminal,
      trailing: _actions(context, ref),
    );
  }

  Widget? _actions(BuildContext context, WidgetRef ref) {
    if (task.state == TaskState.paused) {
      return IconButton(
        tooltip: 'Resume',
        icon: const Icon(Icons.play_arrow),
        onPressed: () => _withRepository(ref, (r) => r.resume(task.taskId)),
      );
    }
    if (task.state == TaskState.failed) {
      return IconButton(
        tooltip: 'Retry',
        icon: const Icon(Icons.refresh),
        onPressed: () => _withRepository(ref, (r) => r.resume(task.taskId)),
      );
    }
    if (task.isResumable && task.state != TaskState.paused) {
      return IconButton(
        tooltip: 'Pause',
        icon: const Icon(Icons.pause),
        onPressed: () => _withRepository(ref, (r) => r.pause(task.taskId)),
      );
    }
    if (task.state == TaskState.completed) {
      return IconButton(
        tooltip: 'Delete',
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _delete(context, ref),
      );
    }
    return null;
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete E${task.episodeNumber}?'),
        content: const Text('The downloaded file is removed from the device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _withRepository(ref, (r) => r.delete(task.taskId));
    }
  }

  Future<void> _withRepository(
    WidgetRef ref,
    Future<void> Function(DownloadRepository r) action,
  ) async {
    final repository = await ref.read(downloadRepositoryProvider.future);
    await action(repository);
  }

  Future<void> _play(BuildContext context, WidgetRef ref, String path) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await ref.read(externalPlayerProvider).openFile(path);
    if (!result.ok && context.mounted) {
      messenger.showSnackBar(
        SnackBar(content: Text('Player: ${result.message ?? 'unavailable'}')),
      );
    }
  }

  static String _stateLabel(TaskState state) {
    switch (state) {
      case TaskState.queued:
        return 'Queued';
      case TaskState.resolving:
        return 'Resolving stream';
      case TaskState.downloading:
        return 'Downloading';
      case TaskState.assembling:
        return 'Assembling';
      case TaskState.completed:
        return 'Completed';
      case TaskState.paused:
        return 'Paused';
      case TaskState.failed:
        return 'Failed';
      case TaskState.cancelled:
        return 'Cancelled';
    }
  }
}
