import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/download_repository.dart';
import '../../domain/models/download_series_group.dart';
import '../../domain/models/download_task.dart';
import '../providers/download_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/empty_state.dart';
import 'download_series_screen.dart';

class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  bool _acting = false;

  @override
  void initState() {
    super.initState();
    // Detect files deleted outside the app when the tab becomes visible.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _validate();
    });
  }

  Future<void> _validate({bool force = false}) async {
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      await repository.validateOutputs(force: force);
    } catch (_) {
      // Validation is best-effort; a missing plugin or storage error
      // must not block the Downloads tab.
    }
  }

  Future<void> _runAction(
    String doneMessage,
    Future<void> Function(DownloadRepository repository) action,
  ) async {
    if (_acting) return;
    setState(() => _acting = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      await action(repository);
      if (mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(doneMessage)));
      }
    } on Object catch (error) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Download action failed: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _deleteSeries(DownloadSeriesGroup group) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${group.title}?'),
        content: Text(
          'Remove all ${group.tasks.length} downloads and their files '
          'from the device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            key: const ValueKey('confirm-delete-series'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete all'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final repository = await ref.read(downloadRepositoryProvider.future);
    for (final task in group.tasks) {
      await repository.delete(task.taskId);
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Deleted ${group.title}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloads = ref.watch(downloadsProvider);
    final tasks = downloads.valueOrNull ?? const <DownloadTask>[];
    final hasRunnable = tasks.any((task) => task.isRunnable);
    final hasPaused = tasks.any((task) => task.state == TaskState.paused);
    final hasFailed = tasks.any((task) => task.state == TaskState.failed);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Downloads'),
        actions: [
          IconButton(
            key: const ValueKey('downloads-refresh'),
            tooltip: 'Check downloaded files',
            icon: const Icon(Icons.refresh),
            onPressed: _acting ? null : () => _validate(force: true),
          ),
          if (hasRunnable || hasPaused || hasFailed)
            PopupMenuButton<_QueueAction>(
              key: const ValueKey('downloads-queue-menu'),
              tooltip: 'Queue actions',
              enabled: !_acting,
              onSelected: (action) {
                switch (action) {
                  case _QueueAction.pauseAll:
                    _runAction(
                      'All downloads paused',
                      (repository) => repository.pauseAll(),
                    );
                  case _QueueAction.resumeAll:
                    _runAction(
                      'Paused downloads resumed',
                      (repository) => repository.resumeAll(),
                    );
                  case _QueueAction.retryFailed:
                    _runAction(
                      'Failed downloads re-queued',
                      (repository) => repository.retryFailed(),
                    );
                }
              },
              itemBuilder: (context) => [
                if (hasRunnable)
                  const PopupMenuItem(
                    value: _QueueAction.pauseAll,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.pause),
                      title: Text('Pause all'),
                    ),
                  ),
                if (hasPaused)
                  const PopupMenuItem(
                    value: _QueueAction.resumeAll,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.play_arrow),
                      title: Text('Resume all'),
                    ),
                  ),
                if (hasFailed)
                  const PopupMenuItem(
                    value: _QueueAction.retryFailed,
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
      body: downloads.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stackTrace) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Downloads unavailable: $error'),
          ),
        ),
        data: (tasks) {
          if (tasks.isEmpty) {
            return const EmptyState(
              title: 'No downloads yet',
              message:
                  'Queue episodes from an anime page and their progress '
                  'shows up here.',
            );
          }
          final groups = groupDownloadsBySeries(tasks);
          return RefreshIndicator(
            onRefresh: () => _validate(force: true),
            child: ListView.separated(
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: groups.length + 1,
              separatorBuilder: (context, index) => index == 0
                  ? const SizedBox.shrink()
                  : const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index == 0) return _QueueSummary(tasks: tasks);
                final group = groups[index - 1];
                return _SeriesRow(
                  group: group,
                  onDelete: () => _deleteSeries(group),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

enum _QueueAction { pauseAll, resumeAll, retryFailed }

class _QueueSummary extends StatelessWidget {
  const _QueueSummary({required this.tasks});

  final List<DownloadTask> tasks;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = tasks.where((task) => task.isRunnable).length;
    final paused = tasks.where((task) => task.state == TaskState.paused).length;
    final failed = tasks.where((task) => task.state == TaskState.failed).length;
    final completed = tasks
        .where((task) => task.state == TaskState.completed)
        .length;
    final total = tasks.fold<int>(0, (sum, task) => sum + task.totalSegments);
    final done = tasks.fold<int>(
      0,
      (sum, task) => sum + task.completedSegments,
    );
    final progress = total > 0 ? done / total : null;
    final percent = progress == null ? null : (progress * 100).round();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Card(
        key: const ValueKey('downloads-summary'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    active > 0 ? Icons.downloading : Icons.download_done,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      active > 0
                          ? '$active active · $paused paused'
                          : paused > 0
                          ? '$paused paused'
                          : failed > 0
                          ? '$failed failed · needs attention'
                          : 'Queue idle',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (percent != null)
                    Text(
                      '$percent%',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                ],
              ),
              if (progress != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(value: progress),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  _SummaryStat(
                    icon: Icons.check_circle_outline,
                    label: '$completed done',
                  ),
                  if (active > 0)
                    _SummaryStat(
                      icon: Icons.hourglass_top,
                      label: '$active active',
                    ),
                  if (paused > 0)
                    _SummaryStat(
                      icon: Icons.pause_circle_outline,
                      label: '$paused paused',
                    ),
                  if (failed > 0)
                    _SummaryStat(
                      icon: Icons.error_outline,
                      label: '$failed failed',
                      color: theme.colorScheme.error,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SummaryStat extends StatelessWidget {
  const _SummaryStat({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tint = color ?? theme.colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: tint),
        const SizedBox(width: 4),
        Text(label, style: theme.textTheme.bodySmall?.copyWith(color: tint)),
      ],
    );
  }
}

class _SeriesRow extends StatelessWidget {
  const _SeriesRow({required this.group, required this.onDelete});

  final DownloadSeriesGroup group;
  final VoidCallback onDelete;

  String get _summary {
    final parts = <String>[
      '${group.tasks.length} '
          '${group.tasks.length == 1 ? 'download' : 'downloads'}',
      if (group.completedCount > 0) '${group.completedCount} done',
      if (group.activeCount > 0) '${group.activeCount} active',
      if (group.pausedCount > 0) '${group.pausedCount} paused',
      if (group.failedCount > 0) '${group.failedCount} failed',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final progress = group.progress;
    final showProgress = progress != null && group.activeCount > 0;
    return ListTile(
      key: ValueKey('download-group-${group.key}'),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => DownloadSeriesScreen(group: group),
        ),
      ),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 44,
          height: 62,
          child: AnimePoster(url: group.posterUrl, title: group.title),
        ),
      ),
      title: Text(group.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_summary),
          if (showProgress) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: progress, minHeight: 4),
            ),
          ],
        ],
      ),
      isThreeLine: showProgress,
      trailing: IconButton(
        key: ValueKey('delete-series-${group.key}'),
        tooltip: 'Delete series downloads',
        icon: const Icon(Icons.delete_outline),
        onPressed: onDelete,
      ),
    );
  }
}
