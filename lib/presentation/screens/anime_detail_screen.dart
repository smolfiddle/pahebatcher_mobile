import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/app_config.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/download_task.dart';
import '../providers/anime_detail_providers.dart';
import '../providers/config_providers.dart';
import '../providers/download_providers.dart';
import '../providers/network_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/error_view.dart';

class AnimeDetailScreen extends ConsumerStatefulWidget {
  const AnimeDetailScreen({super.key, required this.anime});

  final Anime anime;

  @override
  ConsumerState<AnimeDetailScreen> createState() => _AnimeDetailScreenState();
}

class _AnimeDetailScreenState extends ConsumerState<AnimeDetailScreen> {
  final Set<String> _selected = <String>{};
  bool _selecting = false;

  AnimeDetailState _state() =>
      ref.watch(animeDetailControllerProvider(widget.anime.sessionId));

  void _toggleSelection(AnimeRelease release) {
    setState(() {
      _selecting = true;
      if (!_selected.add(release.sessionId)) {
        _selected.remove(release.sessionId);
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

  Future<void> _queueSelected() async {
    final releases = _state()
        .visibleReleases
        .where((release) => _selected.contains(release.sessionId))
        .toList();
    if (releases.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      for (final release in releases) {
        await repository.enqueue(widget.anime, release);
      }
      _clearSelection();
      messenger.showSnackBar(
        SnackBar(content: Text('Queued ${releases.length} episodes')),
      );
    } on AppException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Queue failed: ${error.message}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state();
    final controller = ref.read(
      animeDetailControllerProvider(widget.anime.sessionId).notifier,
    );

    return Scaffold(
      appBar: AppBar(
        leading: _selecting
            ? IconButton(
                tooltip: 'Clear selection',
                icon: const Icon(Icons.close),
                onPressed: _clearSelection,
              )
            : null,
        title: Text(
          _selecting ? '${_selected.length} selected' : widget.anime.title,
        ),
        actions: [
          if (_selecting)
            IconButton(
              tooltip: 'Download selected',
              icon: const Icon(Icons.download),
              onPressed: _selected.isEmpty ? null : _queueSelected,
            )
          else
            _BatchDownloadMenu(anime: widget.anime, detail: state.detail),
        ],
      ),
      body: _body(state, controller, widget.anime),
    );
  }

  Widget _body(
    AnimeDetailState state,
    AnimeDetailController controller,
    Anime anime,
  ) {
    final detail = state.detail;
    if (detail == null) {
      if (state.error != null) {
        return ErrorView(
          error: state.error!,
          onRetry: controller.loadInitial,
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    final releases = state.visibleReleases;
    return Column(
      children: [
        _Header(anime: widget.anime, detail: detail),
        _OrderBar(
          ascending: state.ascending,
          episodeCount: releases.length,
          onToggle: () => controller.setAscending(!state.ascending),
        ),
        if (state.error != null)
          ErrorView(
            error: state.error!,
            onRetry: controller.loadInitial,
            compact: true,
          ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.metrics.extentAfter < 600) {
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => controller.loadMore(),
                );
              }
              return false;
            },
            child: ListView.builder(
              itemCount: releases.length + (detail.hasMorePages ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= releases.length) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final release = releases[index];
                return _ReleaseTile(
                  anime: widget.anime,
                  release: release,
                  selecting: _selecting,
                  selected: _selected.contains(release.sessionId),
                  onToggle: () => _toggleSelection(release),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.anime, required this.detail});

  final Anime anime;
  final AnimeDetail detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 88,
              height: 124,
              child: AnimePoster(
                url: anime.posterUrl,
                title: anime.title,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(anime.title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(
                  [
                    if (anime.year != null) '${anime.year}',
                    if (anime.type != null) anime.type!,
                    '${detail.totalEpisodes} episodes',
                  ].join(' \u00b7 '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final audio in detail.availableAudio)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(audio.label.toUpperCase()),
                        labelStyle: theme.textTheme.labelSmall,
                        side: BorderSide(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.4,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderBar extends StatelessWidget {
  const _OrderBar({
    required this.ascending,
    required this.episodeCount,
    required this.onToggle,
  });

  final bool ascending;
  final int episodeCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Text(
            '$episodeCount releases',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const Spacer(),
          IconButton(
            key: const ValueKey('episode-order-toggle'),
            tooltip: ascending ? 'Oldest first' : 'Newest first',
            icon: Icon(ascending ? Icons.arrow_upward : Icons.arrow_downward),
            onPressed: onToggle,
          ),
        ],
      ),
    );
  }
}

class _ReleaseTile extends ConsumerWidget {
  const _ReleaseTile({
    required this.anime,
    required this.release,
    required this.selecting,
    required this.selected,
    required this.onToggle,
  });

  final Anime anime;
  final AnimeRelease release;
  final bool selecting;
  final bool selected;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final task = ref.watch(downloadTaskIndexProvider)[
        episodeDownloadKey(anime.sessionId, release.number, release.audio)];
    final playablePath = task?.state == TaskState.completed
        ? task?.outputPath?.toFilePath()
        : null;

    final subtitle = [
      if (release.fansub != null && release.fansub!.isNotEmpty)
        release.fansub!,
      release.audio.label.toUpperCase(),
      if (task != null) _stateLabel(task.state),
    ].join(' \u00b7 ');

    return ListTile(
      key: ValueKey('release-${release.sessionId}'),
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
                '${release.number}',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ),
      title: Text(
        release.title ?? 'Episode ${release.number}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _DownloadAction(anime: anime, release: release, task: task),
          IconButton(
            tooltip: playablePath == null
                ? 'Play after download'
                : 'Play episode',
            icon: const Icon(Icons.play_circle_outline),
            onPressed: playablePath == null
                ? null
                : () => _play(context, ref, playablePath),
          ),
        ],
      ),
    );
  }

  static String _stateLabel(TaskState state) {
    switch (state) {
      case TaskState.queued:
        return 'Queued';
      case TaskState.resolving:
        return 'Resolving';
      case TaskState.downloading:
        return 'Downloading';
      case TaskState.assembling:
        return 'Assembling';
      case TaskState.completed:
        return 'Downloaded';
      case TaskState.paused:
        return 'Paused';
      case TaskState.failed:
        return 'Failed';
      case TaskState.cancelled:
        return 'Cancelled';
    }
  }

  Future<void> _play(
    BuildContext context,
    WidgetRef ref,
    String path,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await ref.read(externalPlayerProvider).openFile(path);
    if (!result.ok && context.mounted) {
      messenger.showSnackBar(
        SnackBar(content: Text('Player: ${result.message ?? 'unavailable'}')),
      );
    }
  }
}

class _DownloadAction extends ConsumerWidget {
  const _DownloadAction({
    required this.anime,
    required this.release,
    required this.task,
  });

  final Anime anime;
  final AnimeRelease release;
  final DownloadTask? task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = task;

    if (current != null && current.state == TaskState.completed) {
      return IconButton(
        tooltip: 'Downloaded',
        icon: Icon(Icons.check_circle, color: theme.colorScheme.primary),
        onPressed: null,
      );
    }

    if (current != null && !current.isTerminal) {
      final progress = current.totalSegments > 0
          ? current.completedSegments / current.totalSegments
          : null;
      return IconButton(
        tooltip: 'Downloading',
        icon: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2, value: progress),
        ),
        onPressed: null,
      );
    }

    if (current != null && current.state == TaskState.paused) {
      return IconButton(
        tooltip: 'Resume download',
        icon: const Icon(Icons.play_arrow),
        onPressed: () => _resume(context, ref, current),
      );
    }

    return IconButton(
      tooltip: 'Download episode',
      icon: const Icon(Icons.download_outlined),
      onPressed: () => _enqueue(context, ref),
    );
  }

  Future<void> _enqueue(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      var available = <AudioVariant>{release.audio};
      try {
        available = await ref.read(animePaheRepositoryProvider).availableAudio(
              release,
            );
      } on AppException {
        // Availability is a convenience: fall back to the listed audio.
      }
      var audio = available.contains(release.audio)
          ? release.audio
          : available.first;
      if (available.length > 1 && context.mounted) {
        final chosen = await showDialog<AudioVariant>(
          context: context,
          builder: (dialogContext) => SimpleDialog(
            title: Text('Download E${release.number}'),
            children: [
              for (final variant in AudioVariant.values)
                if (available.contains(variant))
                  ListTile(
                    key: ValueKey('audio-${variant.label}'),
                    leading: Icon(
                      variant == audio
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    ),
                    title: Text(variant.label.toUpperCase()),
                    onTap: () => Navigator.of(dialogContext).pop(variant),
                  ),
            ],
          ),
        );
        if (chosen == null) return;
        audio = chosen;
      }
      await repository.enqueue(anime, release.copyWith(audio: audio));
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Queued E${release.number} '
            '(${audio.label.toUpperCase()})',
          ),
        ),
      );
    } on AppException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Queue failed: ${error.message}')),
      );
    }
  }

  Future<void> _resume(
    BuildContext context,
    WidgetRef ref,
    DownloadTask current,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      await repository.resume(current.taskId);
    } on AppException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Resume failed: ${error.message}')),
      );
    }
  }
}

enum _BatchAction { all, range }

class _BatchDownloadMenu extends ConsumerWidget {
  const _BatchDownloadMenu({required this.anime, required this.detail});

  final Anime anime;
  final AnimeDetail? detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final releases = detail?.releases ?? const <AnimeRelease>[];
    return PopupMenuButton<_BatchAction>(
      key: const ValueKey('batch-download-menu'),
      tooltip: 'Batch download',
      onSelected: (action) {
        switch (action) {
          case _BatchAction.all:
            final audio =
                ref.read(configControllerProvider).valueOrNull?.audio ??
                AudioVariant.sub;
            _queueMany(
              context,
              ref,
              releases.where((release) => release.audio == audio).toList(),
            );
          case _BatchAction.range:
            _showRangeDialog(context, ref, releases);
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: _BatchAction.all,
          child: Text('Download all (config audio)'),
        ),
        PopupMenuItem(
          value: _BatchAction.range,
          child: Text('Download range\u2026'),
        ),
      ],
    );
  }

  Future<void> _queueMany(
    BuildContext context,
    WidgetRef ref,
    List<AnimeRelease> releases,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    if (releases.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('No matching episodes loaded')),
      );
      return;
    }
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      final queued = <String>{};
      for (final release in releases) {
        final task = await repository.enqueue(anime, release);
        queued.add(task.taskId);
      }
      messenger.showSnackBar(
        SnackBar(content: Text('Queued ${queued.length} episodes')),
      );
    } on AppException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Queue failed: ${error.message}')),
      );
    }
  }

  Future<void> _showRangeDialog(
    BuildContext context,
    WidgetRef ref,
    List<AnimeRelease> releases,
  ) async {
    if (releases.isEmpty) return;
    final numbers = releases.map((release) => release.number).toSet().toList()
      ..sort();
    final fromController = TextEditingController(text: '${numbers.first}');
    final toController = TextEditingController(text: '${numbers.last}');
    var audio =
        ref.read(configControllerProvider).valueOrNull?.audio ??
        AudioVariant.sub;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: const Text('Download range'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('range-from'),
                      controller: fromController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'From'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('range-to'),
                      controller: toController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'To'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  for (final variant in AudioVariant.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(variant.label.toUpperCase()),
                        selected: audio == variant,
                        onSelected: releases.any(
                          (release) => release.audio == variant,
                        )
                            ? (_) => setState(() => audio = variant)
                            : null,
                      ),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('range-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Queue'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    final from = int.tryParse(fromController.text.trim());
    final to = int.tryParse(toController.text.trim());
    if (from == null || to == null) return;
    final low = from <= to ? from : to;
    final high = from <= to ? to : from;
    final selected = releases
        .where(
          (release) =>
              release.number >= low &&
              release.number <= high &&
              release.audio == audio,
        )
        .toList();
    if (!context.mounted) return;
    await _queueMany(context, ref, selected);
  }
}
