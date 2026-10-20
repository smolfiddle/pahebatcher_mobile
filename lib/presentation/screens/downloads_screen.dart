import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/download_repository.dart';
import '../../domain/models/download_series_group.dart';
import '../../domain/models/download_task.dart';
import '../providers/download_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/empty_state.dart';

class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  final Set<String> _selected = <String>{};
  bool _selecting = false;

  void _toggleSelection(DownloadTask task) {
    setState(() {
      _selecting = true;
      if (!_selected.add(task.taskId)) {
        _selected.remove(task.taskId);
      }
      if (_selected.isEmpty) _selecting = false;
    });
  }

  void _clearSelection() {
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final context = this.context;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${_selected.length} downloads?'),
        content: const Text(
          'The selected downloaded files are removed from the device.',
        ),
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
    if (confirmed != true) return;
    final ids = _selected.toList();
    final repository = await ref.read(downloadRepositoryProvider.future);
    for (final id in ids) {
      await repository.delete(id);
    }
    _clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    final downloads = ref.watch(downloadsProvider);

    return Scaffold(
      appBar: AppBar(
        leading: _selecting
            ? IconButton(
                tooltip: 'Clear selection',
                icon: const Icon(Icons.close),
                onPressed: _clearSelection,
              )
            : null,
        title: Text(_selecting ? '${_selected.length} selected' : 'Downloads'),
        actions: [
          if (_selecting)
            IconButton(
              tooltip: 'Delete selected',
              icon: const Icon(Icons.delete_outline),
              onPressed: _selected.isEmpty ? null : _deleteSelected,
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
          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: groups.length,
            separatorBuilder: (context, index) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final group = groups[index];
              return _SeriesTile(
                group: group,
                selecting: _selecting,
                isSelected: (task) => _selected.contains(task.taskId),
                onToggle: _toggleSelection,
              );
            },
          );
        },
      ),
    );
  }
}

class _SeriesTile extends StatelessWidget {
  const _SeriesTile({
    required this.group,
    required this.selecting,
    required this.isSelected,
    required this.onToggle,
  });

  final DownloadSeriesGroup group;
  final bool selecting;
  final bool Function(DownloadTask task) isSelected;
  final void Function(DownloadTask task) onToggle;

  String get _summary {
    final parts = <String>[
      '${group.tasks.length} '
          '${group.tasks.length == 1 ? 'download' : 'downloads'}',
      if (group.completedCount > 0) '${group.completedCount} done',
      if (group.activeCount > 0) '${group.activeCount} active',
      if (group.pausedCount > 0) '${group.pausedCount} paused',
      if (group.failedCount > 0) '${group.failedCount} failed',
    ];
    return parts.join(' \u00b7 ');
  }

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      key: ValueKey('download-group-${group.key}'),
      initiallyExpanded: true,
      shape: const Border(),
      collapsedShape: const Border(),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 44,
          height: 62,
          child: AnimePoster(url: group.posterUrl, title: group.title),
        ),
      ),
      title: Text(group.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(_summary),
      children: [
        for (var index = 0; index < group.tasks.length; index++) ...[
          if (index > 0) const Divider(height: 1, indent: 72),
          _TaskTile(
            task: group.tasks[index],
            selecting: selecting,
            selected: isSelected(group.tasks[index]),
            onToggle: () => onToggle(group.tasks[index]),
          ),
        ],
      ],
    );
  }
}

class _TaskTile extends ConsumerWidget {
  const _TaskTile({
    required this.task,
    required this.selecting,
    required this.selected,
    required this.onToggle,
  });

  final DownloadTask task;
  final bool selecting;
  final bool selected;
  final VoidCallback onToggle;

  Future<void> _withRepository(
    WidgetRef ref,
    Future<void> Function(DownloadRepository repository) action,
  ) async {
    final repository = await ref.read(downloadRepositoryProvider.future);
    await action(repository);
  }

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
      key: ValueKey('download-task-${task.taskId}'),
      selected: selected,
      onLongPress: onToggle,
      onTap: selecting
          ? onToggle
          : playablePath == null
          ? null
          : () => _play(context, ref, playablePath),
      leading: selecting
          ? Checkbox(value: selected, onChanged: (_) => onToggle())
          : CircleAvatar(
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
      trailing: selecting
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (task.isResumable && task.state != TaskState.paused)
                  IconButton(
                    tooltip: 'Pause',
                    icon: const Icon(Icons.pause),
                    onPressed: () => _withRepository(
                      ref,
                      (repository) => repository.pause(task.taskId),
                    ),
                  ),
                if (task.state == TaskState.paused ||
                    task.state == TaskState.failed)
                  IconButton(
                    tooltip: task.state == TaskState.failed
                        ? 'Retry'
                        : 'Resume',
                    icon: const Icon(Icons.play_arrow),
                    onPressed: () => _withRepository(
                      ref,
                      (repository) => repository.resume(task.taskId),
                    ),
                  ),
                if (task.state == TaskState.completed)
                  IconButton(
                    tooltip: 'Delete download',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _confirmDelete(context, ref, task.taskId),
                  ),
                if (task.state != TaskState.completed &&
                    task.state != TaskState.cancelled)
                  IconButton(
                    tooltip: 'Cancel',
                    icon: const Icon(Icons.close),
                    onPressed: () => _withRepository(
                      ref,
                      (repository) => repository.cancel(task.taskId),
                    ),
                  ),
              ],
            ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    String taskId,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete download?'),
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
      await _withRepository(ref, (repository) => repository.delete(taskId));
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

  Future<void> _play(BuildContext context, WidgetRef ref, String path) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await ref.read(externalPlayerProvider).openFile(path);
    if (!result.ok && context.mounted) {
      messenger.showSnackBar(
        SnackBar(content: Text('Player: ${result.message ?? 'unavailable'}')),
      );
    }
  }
}
