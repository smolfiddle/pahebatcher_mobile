import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/download_series_group.dart';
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted ${group.title}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloads = ref.watch(downloadsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Downloads')),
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
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: groups.length,
              separatorBuilder: (context, index) => const Divider(height: 1),
              itemBuilder: (context, index) => _SeriesRow(
                group: groups[index],
                onDelete: () => _deleteSeries(groups[index]),
              ),
            ),
          );
        },
      ),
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
    return parts.join(' \u00b7 ');
  }

  @override
  Widget build(BuildContext context) {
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
      subtitle: Text(_summary),
      trailing: IconButton(
        key: ValueKey('delete-series-${group.key}'),
        tooltip: 'Delete series downloads',
        icon: const Icon(Icons.delete_outline),
        onPressed: onDelete,
      ),
    );
  }
}
