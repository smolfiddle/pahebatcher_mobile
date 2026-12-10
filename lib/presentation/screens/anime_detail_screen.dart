import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/download_repository.dart';
import '../../domain/audio_selection.dart';
import '../../domain/errors.dart';
import '../../domain/hosts.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/app_config.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/download_task.dart';
import '../../domain/title_key.dart';
import '../providers/anime_detail_providers.dart';
import '../providers/config_providers.dart';
import '../providers/download_providers.dart';
import '../providers/network_providers.dart';
import '../providers/stream_providers.dart';
import '../providers/watched_providers.dart';
import '../providers/watchlist_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/app_feedback.dart';
import '../widgets/auto_retry_failed.dart';
import '../widgets/error_view.dart';
import '../widgets/task_helpers.dart';

class AnimeDetailScreen extends ConsumerStatefulWidget {
  const AnimeDetailScreen({super.key, required this.anime});

  final Anime anime;

  @override
  ConsumerState<AnimeDetailScreen> createState() => _AnimeDetailScreenState();
}

class _AnimeDetailScreenState extends ConsumerState<AnimeDetailScreen> {
  final Set<String> _selected = <String>{};
  bool _selecting = false;

  /// Per-series audio chosen on this screen (header chips). Null means
  /// "follow the AppConfig default". This is intentionally not persisted:
  /// Settings remains the global default, the chips override it for this
  /// series only (user report, 2026-12-07: DUB had to be switched in
  /// Settings with no on-screen selector).
  AudioVariant? _chosenAudio;

  /// True while a batch load-all is running (swarm D3-04): the batch bar
  /// disables itself and shows progress instead of looking dead, and a
  /// second tap cannot double-enqueue.
  bool _batchBusy = false;

  AnimeDetailState _state() => ref.watch(
    animeDetailControllerProvider((
      sessionId: widget.anime.sessionId,
      titleHint: widget.anime.title,
    )),
  );

  /// Read-only variant for event handlers (ref.watch is build-only).
  AnimeDetailState _readState() => ref.read(
    animeDetailControllerProvider((
      sessionId: widget.anime.sessionId,
      titleHint: widget.anime.title,
    )),
  );

  AudioVariant _configuredAudio() =>
      ref.read(configControllerProvider).valueOrNull?.audio ?? AudioVariant.sub;

  AudioVariant _effectiveAudio(
    AnimeDetailState state,
    AudioVariant configured,
  ) {
    final available = state.availableAudio.toSet();
    final chosen = _chosenAudio;
    if (chosen != null && (available.isEmpty || available.contains(chosen))) {
      return chosen;
    }
    return preferredAudio(configured, available);
  }

  void _toggleSelection(AnimeRelease release) {
    HapticFeedback.lightImpact();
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

  /// Bulk watched toggle for select mode (2026-12-10): marks every selected
  /// episode watched, or unwatched when all selected already are.
  Future<void> _toggleSelectedWatched() async {
    final state = _readState();
    final numbers = state.visibleReleases
        .where((release) => _selected.contains(release.sessionId))
        .map((release) => release.number)
        .toSet()
        .toList();
    if (numbers.isEmpty) return;
    final controller = ref.read(watchedProvider.notifier);
    final allWatched = numbers.every(
      (n) => controller.isWatched(widget.anime.title, n),
    );
    final messenger = ScaffoldMessenger.of(context);
    try {
      await controller.setWatchedMany(widget.anime.title, numbers, !allWatched);
      _clearSelection();
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              allWatched
                  ? 'Marked ${numbers.length} unwatched'
                  : 'Marked ${numbers.length} watched',
            ),
          ),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Watched update failed: ${friendlyErrorMessage(error)}',
            ),
          ),
        );
      }
    }
  }

  Future<void> _queueSelected() async {
    final state = _readState();
    final detail = state.detail;
    if (detail == null) return;
    final selectedNumbers = state.visibleReleases
        .where((release) => _selected.contains(release.sessionId))
        .map((release) => release.number)
        .toSet();
    if (selectedNumbers.isEmpty) return;
    final available = state.availableAudio.toSet();
    final audio = _effectiveAudio(state, _configuredAudio());
    final releases = oneReleasePerEpisode(
      detail.releases,
      audio,
      available,
    ).where((release) => selectedNumbers.contains(release.number)).toList();
    if (releases.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      final outcomes = await repository.enqueueMany(widget.anime, releases);
      var queued = 0;
      var present = 0;
      var reactivated = 0;
      for (final outcome in outcomes) {
        switch (outcome.status) {
          case EnqueueStatus.queued:
            queued++;
          case EnqueueStatus.alreadyPresent:
            present++;
          case EnqueueStatus.reactivated:
            reactivated++;
        }
      }
      _clearSelection();
      final paused = outcomes.any(
        (outcome) => outcome.task.state == TaskState.paused,
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${describeEnqueueOutcome(queued, present, reactivated)}'
            '${paused ? ' \u00b7 downloads paused' : ''}',
          ),
        ),
      );
    } on AppException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Queue failed: ${error.message}')),
      );
    }
  }

  Future<void> _toggleWatchlist() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final added = await ref
          .read(watchlistControllerProvider.notifier)
          .toggle(widget.anime);
      HapticFeedback.lightImpact();
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              added ? 'Added to Watchlist' : 'Removed from Watchlist',
            ),
          ),
        );
    } on Object catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Watchlist failed: ${friendlyErrorMessage(error)}'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state();
    final controller = ref.read(
      animeDetailControllerProvider((
        sessionId: widget.anime.sessionId,
        titleHint: widget.anime.title,
      )).notifier,
    );
    final saved =
        ref
            .watch(watchlistControllerProvider)
            .valueOrNull
            ?.any((entry) => entry.matches(widget.anime)) ??
        false;
    // Watch (not read) the config so the batch label follows a Settings
    // change even while this screen is already built.
    final configuredAudio =
        ref.watch(configControllerProvider).valueOrNull?.audio ??
        AudioVariant.sub;
    final effectiveAudio = _effectiveAudio(state, configuredAudio);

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
          if (_selecting) ...[
            IconButton(
              key: const ValueKey('mark-selected-watched'),
              tooltip: 'Mark selected watched/unwatched',
              icon: const Icon(Icons.visibility_outlined),
              onPressed: _selected.isEmpty ? null : _toggleSelectedWatched,
            ),
            IconButton(
              tooltip: 'Download selected',
              icon: const Icon(Icons.download),
              onPressed: _selected.isEmpty ? null : _queueSelected,
            ),
          ] else ...[
            // Visible select-mode entry (swarm D3-07): selection was
            // long-press-only and undiscoverable.
            IconButton(
              key: const ValueKey('episode-select-mode'),
              tooltip: 'Select episodes',
              icon: const Icon(Icons.checklist),
              onPressed: () => setState(() => _selecting = true),
            ),
            IconButton(
              key: const ValueKey('watchlist-toggle'),
              tooltip: saved ? 'Remove from Watchlist' : 'Add to Watchlist',
              icon: Icon(saved ? Icons.bookmark : Icons.bookmark_border),
              onPressed: _toggleWatchlist,
            ),
          ],
        ],
      ),
      body: _body(state, controller, widget.anime, effectiveAudio),
    );
  }

  Widget _body(
    AnimeDetailState state,
    AnimeDetailController controller,
    Anime anime,
    AudioVariant effectiveAudio,
  ) {
    final detail = state.detail;
    if (detail == null) {
      if (state.error != null) {
        return ErrorView(error: state.error!, onRetry: controller.loadInitial);
      }
      return const Center(child: CircularProgressIndicator());
    }

    final releases = state.visibleReleases;
    final watchedSet = ref.watch(watchedProvider);
    final watchedCount = releases
        .where((r) => isWatchedEpisode(watchedSet, anime.title, r.number))
        .length;
    return Column(
      children: [
        AutoRetryFailed(animeTitle: widget.anime.title),
        _Header(
          anime: widget.anime,
          detail: detail,
          audioVariants: state.availableAudio,
          selectedAudio: effectiveAudio,
          onAudioSelected: (variant) => setState(() => _chosenAudio = variant),
        ),
        if (!_selecting)
          _BatchActionsBar(
            audio: effectiveAudio,
            busy: _batchBusy,
            onAll: _startAll,
            onRange: _startRange,
          ),
        _OrderBar(
          ascending: state.ascending,
          episodeCount: releases.length,
          watchedCount: watchedCount,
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
                  // Spinner only while a page load is actually running
                  // (swarm D3-19): idle/error states are signaled by the
                  // error card above the list, not a perpetual spinner.
                  if (!state.loadingMore) return const SizedBox.shrink();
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
                  preferredAudio: effectiveAudio,
                  seriesAvailable: state.availableAudio.toSet(),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Future<T> _withBatchBusy<T>(Future<T> Function() action) async {
    if (_batchBusy) throw StateError('batch already running');
    setState(() => _batchBusy = true);
    try {
      return await action();
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _startAll() async {
    if (_batchBusy) return;
    final state = _readState();
    final available = state.availableAudio.toSet();
    final audio = _effectiveAudio(state, _configuredAudio());
    await _withBatchBusy(() async {
      final all = await _loadAllReleases(
        state.detail?.releases ?? const <AnimeRelease>[],
      );
      if (!mounted) return;
      await _queueMany(
        context,
        ref,
        oneReleasePerEpisode(all, audio, available),
      );
    });
  }

  Future<void> _startRange() async {
    if (_batchBusy) return;
    final state = _readState();
    // Parity with Download all (swarm D3-05): fetch every page first so
    // the range defaults/bounds cover the whole series, with the batch
    // bar showing progress during the load.
    final all = await _withBatchBusy(
      () => _loadAllReleases(state.detail?.releases ?? const <AnimeRelease>[]),
    );
    if (!mounted) return;
    await _showRangeDialog(
      context,
      ref,
      all,
      state.availableAudio.toSet(),
      _effectiveAudio(state, _configuredAudio()),
    );
  }

  /// Loads every remaining page so a batch never misses releases that have
  /// not been fetched yet.
  Future<List<AnimeRelease>> _loadAllReleases(List<AnimeRelease> loaded) async {
    var all = loaded;
    final controller = ref.read(
      animeDetailControllerProvider((
        sessionId: widget.anime.sessionId,
        titleHint: widget.anime.title,
      )).notifier,
    );
    while (true) {
      final state = ref.read(
        animeDetailControllerProvider((
          sessionId: widget.anime.sessionId,
          titleHint: widget.anime.title,
        )),
      );
      final detail = state.detail;
      if (detail == null || !detail.hasMorePages) break;
      await controller.loadMore();
      final updated = ref.read(
        animeDetailControllerProvider((
          sessionId: widget.anime.sessionId,
          titleHint: widget.anime.title,
        )),
      );
      final newReleases = updated.detail?.releases;
      if (newReleases == null || newReleases.length == all.length) break;
      all = newReleases;
    }
    return all;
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
      final outcomes = await repository.enqueueMany(widget.anime, releases);
      var queued = 0;
      var present = 0;
      var reactivated = 0;
      for (final outcome in outcomes) {
        switch (outcome.status) {
          case EnqueueStatus.queued:
            queued++;
          case EnqueueStatus.alreadyPresent:
            present++;
          case EnqueueStatus.reactivated:
            reactivated++;
        }
      }
      final paused = outcomes.any(
        (outcome) => outcome.task.state == TaskState.paused,
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${describeEnqueueOutcome(queued, present, reactivated)}'
            '${paused ? ' \u00b7 downloads paused' : ''}',
          ),
        ),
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
    Set<AudioVariant> available,
    AudioVariant initialAudio,
  ) async {
    if (releases.isEmpty) return;
    final numbers = releases.map((release) => release.number).toSet().toList()
      ..sort();
    final fromController = TextEditingController(text: '${numbers.first}');
    final toController = TextEditingController(text: '${numbers.last}');
    final offered = [
      for (final variant in const [AudioVariant.sub, AudioVariant.dub])
        if (available.contains(variant)) variant,
    ];
    final variants = offered.isEmpty
        ? const [AudioVariant.sub, AudioVariant.dub]
        : offered;
    var audio = preferredAudio(initialAudio, available);
    String? rangeError;

    bool? confirmed;
    late String fromText;
    late String toText;
    try {
      confirmed = await showDialog<bool>(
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
                    for (final variant in variants)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(variant.label.toUpperCase()),
                          selected: audio == variant,
                          onSelected: (_) => setState(() => audio = variant),
                        ),
                      ),
                  ],
                ),
                if (rangeError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    rangeError!,
                    key: const ValueKey('range-error'),
                    style: Theme.of(dialogContext).textTheme.bodySmall
                        ?.copyWith(
                          color: Theme.of(dialogContext).colorScheme.error,
                        ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: const ValueKey('range-confirm'),
                onPressed: () {
                  // Inline validation (swarm D3-05): typos and out-of-loaded
                  // -range values say so instead of failing silently.
                  final from = int.tryParse(fromController.text.trim());
                  final to = int.tryParse(toController.text.trim());
                  if (from == null || to == null) {
                    setState(
                      () =>
                          rangeError = 'Enter episode numbers for From and To.',
                    );
                    return;
                  }
                  final low = from <= to ? from : to;
                  final high = from <= to ? to : from;
                  if (low < numbers.first || high > numbers.last) {
                    setState(
                      () => rangeError =
                          'Loaded episodes are ${numbers.first}–${numbers.last}.',
                    );
                    return;
                  }
                  Navigator.of(dialogContext).pop(true);
                },
                child: const Text('Queue'),
              ),
            ],
          ),
        ),
      );
    } finally {
      fromText = fromController.text;
      toText = toController.text;
      fromController.dispose();
      toController.dispose();
    }
    if (confirmed != true) return;

    final from = int.tryParse(fromText.trim());
    final to = int.tryParse(toText.trim());
    if (from == null || to == null) return;
    final low = from <= to ? from : to;
    final high = from <= to ? to : from;
    final selected = oneReleasePerEpisode(releases, audio, available)
        .where((release) => release.number >= low && release.number <= high)
        .toList();
    if (!context.mounted) return;
    await _queueMany(context, ref, selected);
  }
}

class _BatchActionsBar extends StatelessWidget {
  const _BatchActionsBar({
    required this.audio,
    required this.busy,
    required this.onAll,
    required this.onRange,
  });

  final AudioVariant audio;

  /// A batch load-all is in flight (swarm D3-04): buttons disable and the
  /// primary button shows progress instead of appearing dead.
  final bool busy;
  final VoidCallback onAll;
  final VoidCallback onRange;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              key: const ValueKey('batch-download-all-button'),
              onPressed: busy ? null : onAll,
              icon: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download),
              label: Text(
                busy
                    ? 'Loading episodes…'
                    : 'Download all (${audio.label.toUpperCase()})',
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              key: const ValueKey('batch-download-range-button'),
              onPressed: busy ? null : onRange,
              icon: const Icon(Icons.format_list_numbered),
              label: const Text('Range'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.anime,
    required this.detail,
    required this.audioVariants,
    required this.selectedAudio,
    required this.onAudioSelected,
  });

  final Anime anime;
  final AnimeDetail detail;
  final List<AudioVariant> audioVariants;
  final AudioVariant selectedAudio;
  final ValueChanged<AudioVariant> onAudioSelected;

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
                expanded: true,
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
                    for (final audio in audioVariants)
                      if (audioVariants.length > 1)
                        ChoiceChip(
                          key: ValueKey('series-audio-${audio.label}'),
                          visualDensity: VisualDensity.compact,
                          label: Text(audio.label.toUpperCase()),
                          labelStyle: theme.textTheme.labelSmall,
                          selected: audio == selectedAudio,
                          onSelected: (_) => onAudioSelected(audio),
                        )
                      else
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
    required this.watchedCount,
    required this.onToggle,
  });

  final bool ascending;
  final int episodeCount;
  final int watchedCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Text(
            watchedCount > 0
                ? '$episodeCount episodes · $watchedCount watched'
                : '$episodeCount episodes',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const Spacer(),
          IconButton(
            key: const ValueKey('episode-order-toggle'),
            // Tooltip names the RESULTING order (swarm D3-17).
            tooltip: ascending ? 'Show newest first' : 'Show oldest first',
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
    required this.preferredAudio,
    required this.seriesAvailable,
  });

  final Anime anime;
  final AnimeRelease release;
  final bool selecting;
  final bool selected;
  final VoidCallback onToggle;
  final AudioVariant preferredAudio;
  final Set<AudioVariant> seriesAvailable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Per-key select (P6.5 PERF-08): the tile rebuilds only when one of its
    // own tasks changes, not on every emission of the full task list.
    final episodeTasks = <DownloadTask>[];
    for (final audio in AudioVariant.values) {
      final key = episodeLibraryKey(
        anime.title,
        release.number,
        audio,
        edition: release.edition,
      );
      final task = ref.watch(
        downloadTaskIndexProvider.select((index) => index[key]),
      );
      if (task != null) episodeTasks.add(task);
    }
    DownloadTask? task;
    for (final candidate in episodeTasks) {
      if (candidate.state == TaskState.completed) {
        task = candidate;
        break;
      }
    }
    if (task == null) {
      for (final candidate in episodeTasks) {
        if (!candidate.isTerminal) {
          task = candidate;
          break;
        }
      }
    }
    task ??= episodeTasks.isEmpty ? null : episodeTasks.first;
    final playablePath = task?.state == TaskState.completed
        ? task?.outputPath?.toString()
        : null;
    final watched = ref.watch(
      watchedEpisodeProvider(watchedEpisodeKey(anime.title, release.number)),
    );
    final subtitle = [
      if (release.fansub != null && release.fansub!.isNotEmpty) release.fansub!,
      if (watched) 'Watched',
      if (task != null) taskStateLabel(task.state),
    ].join(' \u00b7 ');

    return ListTile(
      key: ValueKey('release-${release.sessionId}'),
      selected: selected,
      onLongPress: onToggle,
      onTap: selecting
          ? onToggle
          : () =>
                _showEpisodeActions(context, ref, playablePath, task, watched),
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
        style: watched
            ? theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              )
            : null,
      ),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      trailing: _DownloadAction(
        anime: anime,
        release: release,
        task: task,
        preferredAudio: preferredAudio,
        seriesAvailable: seriesAvailable,
        onCompletedTap: () =>
            _showEpisodeActions(context, ref, playablePath, task, watched),
      ),
    );
  }

  Future<void> _showEpisodeActions(
    BuildContext context,
    WidgetRef ref,
    String? playablePath,
    DownloadTask? task,
    bool watched,
  ) async {
    final state = task?.state;
    final action = await showModalBottomSheet<_EpisodeAction>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (playablePath != null)
              ListTile(
                key: const ValueKey('episode-play'),
                leading: const Icon(Icons.play_circle_outline),
                title: const Text('Play downloaded'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_EpisodeAction.play),
              ),
            ListTile(
              key: const ValueKey('episode-stream'),
              leading: const Icon(Icons.live_tv_outlined),
              title: const Text('Stream'),
              subtitle: const Text('Open in your video player'),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_EpisodeAction.stream),
            ),
            ListTile(
              key: const ValueKey('episode-watched-toggle'),
              leading: Icon(watched ? Icons.visibility_off : Icons.visibility),
              title: Text(watched ? 'Mark unwatched' : 'Mark watched'),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_EpisodeAction.watchedToggle),
            ),
            // State-aware download actions (defect D-18): never offer a
            // duplicate download for a completed or active episode.
            if (state == TaskState.paused)
              ListTile(
                key: const ValueKey('episode-resume'),
                leading: const Icon(Icons.play_arrow),
                title: const Text('Resume download'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_EpisodeAction.resume),
              )
            else if (state == TaskState.failed)
              ListTile(
                key: const ValueKey('episode-retry'),
                leading: const Icon(Icons.refresh),
                title: const Text('Retry download'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_EpisodeAction.resume),
              )
            else if (state == null || state == TaskState.cancelled)
              ListTile(
                key: const ValueKey('episode-download'),
                leading: const Icon(Icons.download_outlined),
                title: const Text('Download'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_EpisodeAction.download),
              )
            else if (!task!.isTerminal)
              ListTile(
                key: const ValueKey('episode-pause'),
                leading: const Icon(Icons.pause),
                title: const Text('Pause download'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_EpisodeAction.pause),
              ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case _EpisodeAction.watchedToggle:
        try {
          await ref
              .read(watchedProvider.notifier)
              .toggle(anime.title, release.number);
        } on Object catch (error) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Watched update failed: ${friendlyErrorMessage(error)}',
                ),
              ),
            );
          }
        }
      case _EpisodeAction.play:
        if (playablePath != null) {
          final opened = await playDownloadedFile(context, ref, playablePath);
          if (opened) {
            await ref
                .read(watchedProvider.notifier)
                .markWatchedQuietly(anime.title, release.number);
          }
        }
      case _EpisodeAction.stream:
        await _stream(context, ref);
      case _EpisodeAction.download:
        await _enqueueEpisode(
          context,
          ref,
          anime,
          release,
          preferredAudioOverride: preferredAudio,
          seriesAvailable: seriesAvailable,
        );
      case _EpisodeAction.resume:
        final repository = await ref.read(downloadRepositoryProvider.future);
        final target = task;
        if (target != null) {
          await repository.resume(target.taskId);
        }
      case _EpisodeAction.pause:
        final repository = await ref.read(downloadRepositoryProvider.future);
        final target = task;
        if (target != null) {
          await repository.pause(target.taskId);
        }
      case null:
        break;
    }
  }

  Future<void> _stream(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final config = ref.read(configControllerProvider).valueOrNull;
    final quality = qualityFromLabel(config?.quality.label);
    // Cancellable resolve (swarm D3-01): the old dialog trapped the user
    // (barrierDismissible:false + PopScope canPop:false) until the resolve
    // timed out on its own. Cancel now aborts the resolve token.
    final cancelToken = CancelToken();
    var dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => BusyDialog(
        message: 'Resolving E${release.number} stream\u2026',
        onCancel: () {
          dialogOpen = false;
          cancelToken.cancel();
          Navigator.of(dialogContext).pop();
        },
      ),
    );
    try {
      final stream = await ref
          .read(animePaheRepositoryProvider)
          .resolveStream(
            release.copyWith(audio: preferredAudio),
            quality: quality,
            cancel: cancelToken,
          );
      if (cancelToken.isCancelled) return;
      final session = ref.read(streamSessionProvider);
      final local = await session.start(
        release.copyWith(audio: stream.audio),
        quality,
        resolved: stream,
      );
      if (cancelToken.isCancelled) {
        await session.stop();
        return;
      }
      if (!context.mounted) return;
      final result = await ref
          .read(externalPlayerProvider)
          .openStream(local.toString());
      if (result.ok) {
        await ref
            .read(watchedProvider.notifier)
            .markWatchedQuietly(anime.title, release.number);
      }
      if (!result.ok) {
        await session.stop();
        if (context.mounted) {
          messenger.showSnackBar(
            SnackBar(
              content: Text('Stream: ${result.message ?? 'unavailable'}'),
            ),
          );
        }
      }
    } on AppException catch (error) {
      if (!cancelToken.isCancelled) {
        messenger.showSnackBar(
          SnackBar(content: Text('Stream failed: ${error.message}')),
        );
      }
    } catch (_) {
      if (!cancelToken.isCancelled) {
        messenger.showSnackBar(const SnackBar(content: Text('Stream failed')));
      }
    } finally {
      if (dialogOpen && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }
}

enum _EpisodeAction { play, stream, download, resume, pause, watchedToggle }

/// Truthful batch message (defect D-18): queued / already present /
/// reactivated counts instead of a bare task-ID total.
String describeEnqueueOutcome(int queued, int present, int reactivated) {
  final parts = <String>[
    if (queued > 0) '$queued queued',
    if (reactivated > 0) '$reactivated reactivated',
    if (present > 0) '$present already present',
  ];
  if (parts.isEmpty) return 'Nothing to queue';
  return parts.join(' \u00b7 ');
}

Future<void> _enqueueEpisode(
  BuildContext context,
  WidgetRef ref,
  Anime anime,
  AnimeRelease release, {
  AudioVariant? preferredAudioOverride,
  Set<AudioVariant>? seriesAvailable,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final repository = await ref.read(downloadRepositoryProvider.future);
    var available = <AudioVariant>{release.audio};
    try {
      available = await ref
          .read(animePaheRepositoryProvider)
          .availableAudio(release);
    } on AppException {
      // Availability is a convenience: fall back to the listed audio.
    }
    // The visible release is the lowest-index audio per episode and a
    // failed probe leaves only that one variant, which silently forced
    // SUB even with DUB configured. The series-level availability (feed
    // sessions + earlier probes) keeps the other audio offerable.
    if (seriesAvailable != null) {
      available = {...available, ...seriesAvailable};
    }
    final configured =
        preferredAudioOverride ??
        ref.read(configControllerProvider).valueOrNull?.audio ??
        AudioVariant.sub;
    final preferred = preferredAudio(configured, available);
    var audio = available.contains(preferred)
        ? preferred
        : available.contains(release.audio)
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
    final outcome = await repository.enqueue(
      anime,
      release.copyWith(audio: audio),
    );
    final paused = outcome.task.state == TaskState.paused;
    final suffix = paused ? ' · downloads paused' : '';
    final label = switch (outcome.status) {
      EnqueueStatus.queued =>
        'Queued E${release.number} (${audio.label.toUpperCase()})$suffix',
      EnqueueStatus.reactivated =>
        'Retrying E${release.number} (${audio.label.toUpperCase()})$suffix',
      EnqueueStatus.alreadyPresent =>
        'E${release.number} ${outcome.message ?? 'already present'}',
    };
    messenger.showSnackBar(SnackBar(content: Text(label)));
  } on AppException catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text('Queue failed: ${error.message}')),
    );
  }
}

class _DownloadAction extends ConsumerWidget {
  const _DownloadAction({
    required this.anime,
    required this.release,
    required this.task,
    required this.preferredAudio,
    required this.seriesAvailable,
    required this.onCompletedTap,
  });

  final Anime anime;
  final AnimeRelease release;
  final DownloadTask? task;
  final AudioVariant preferredAudio;
  final Set<AudioVariant> seriesAvailable;
  final VoidCallback onCompletedTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = task;

    if (current != null && current.state == TaskState.completed) {
      // Tappable (swarm D3-21): opens the same episode action sheet as the
      // row tap instead of a dead disabled button that sounds actionable.
      return IconButton(
        tooltip: 'Downloaded — tap for options',
        icon: Icon(Icons.check_circle, color: theme.colorScheme.primary),
        onPressed: onCompletedTap,
      );
    }

    // Paused is non-terminal: it must be matched before the active branch
    // or the row shows a dead spinner and can never resume (audit N9).
    if (current != null && current.state == TaskState.paused) {
      return IconButton(
        tooltip: 'Resume download',
        icon: const Icon(Icons.play_arrow),
        onPressed: () => _resume(context, ref, current),
      );
    }

    if (current != null && current.state == TaskState.failed) {
      return IconButton(
        tooltip: 'Retry download',
        icon: Icon(Icons.refresh, color: theme.colorScheme.error),
        onPressed: () => _resume(context, ref, current),
      );
    }

    if (current != null && !current.isTerminal) {
      final progress = current.totalSegments > 0
          ? current.completedSegments / current.totalSegments
          : null;
      return IconButton(
        tooltip: 'Pause download',
        icon: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2, value: progress),
        ),
        onPressed: () => _pause(context, ref, current),
      );
    }

    return IconButton(
      tooltip: 'Download episode',
      icon: const Icon(Icons.download_outlined),
      onPressed: () => _enqueue(context, ref),
    );
  }

  Future<void> _enqueue(BuildContext context, WidgetRef ref) {
    return _enqueueEpisode(
      context,
      ref,
      anime,
      release,
      preferredAudioOverride: preferredAudio,
      seriesAvailable: seriesAvailable,
    );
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

  Future<void> _pause(
    BuildContext context,
    WidgetRef ref,
    DownloadTask current,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      await repository.pause(current.taskId);
    } on AppException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Pause failed: ${error.message}')),
      );
    }
  }
}
