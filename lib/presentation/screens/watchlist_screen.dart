import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/watchlist_check_service.dart';
import '../../domain/models/watchlist_entry.dart';
import '../providers/watchlist_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/empty_state.dart';
import 'anime_detail_screen.dart';

/// Short human-readable age for the watchlist "last checked" subtitle.
String _timeAgo(DateTime at) {
  final delta = DateTime.now().difference(at);
  if (delta.inMinutes < 1) return 'just now';
  if (delta.inHours < 1) return '${delta.inMinutes}m ago';
  if (delta.inDays < 1) return '${delta.inHours}h ago';
  return '${delta.inDays}d ago';
}

class WatchlistScreen extends ConsumerStatefulWidget {
  const WatchlistScreen({super.key});

  @override
  ConsumerState<WatchlistScreen> createState() => _WatchlistScreenState();
}

class _WatchlistScreenState extends ConsumerState<WatchlistScreen> {
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    // Foreground auto-check on launch for stale opted-in entries (port §7).
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoCheck());
  }

  Future<void> _autoCheck() async {
    if (_checking || !mounted) return;
    setState(() => _checking = true);
    try {
      await ref
          .read(watchlistControllerProvider.notifier)
          .autoCheckIfStale();
    } catch (_) {
      // Best effort; the manual Check now remains available.
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _checkAll() async {
    if (_checking) return;
    setState(() => _checking = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final summary = await ref
          .read(watchlistControllerProvider.notifier)
          .checkNow();
      if (mounted) messenger.showSnackBar(SnackBar(content: Text(_describe(summary))));
    } catch (error) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Check failed: $error')));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _checkOne(WatchlistEntry entry) async {
    if (_checking) return;
    setState(() => _checking = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final summary = await ref
          .read(watchlistControllerProvider.notifier)
          .checkNow(entries: [entry]);
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text(_describe(summary))));
      }
    } catch (error) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Check failed: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  String _describe(WatchlistCheckSummary summary) {
    final parts = <String>[
      '${summary.newQueued} queued',
      '${summary.alreadyPresent} already present',
      '${summary.deletedSkipped} deleted skipped',
      if (summary.failed > 0) '${summary.failed} failed',
      if (summary.paused) 'downloads paused',
    ];
    return parts.join(' · ');
  }

  Future<void> _relink(WatchlistEntry entry) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final controller = ref.read(watchlistControllerProvider.notifier);

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 16),
              Text('Searching for new session…'),
            ],
          ),
        ),
      ),
    );

    try {
      final result = await controller.relink(entry.anime);
      final message = switch (result.status) {
        RelinkStatus.relinked => 'Relinked to ${result.newSessionId}',
        RelinkStatus.notFound =>
          'No new session found. Link may still be active.',
        RelinkStatus.ambiguous => 'Multiple matches found; cannot auto-relink.',
        RelinkStatus.unknownTitle => 'Title unknown; cannot search.',
      };
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('Relink failed: $error')));
    } finally {
      if (mounted) navigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(watchlistControllerProvider);
    final entries = state.valueOrNull ?? const <WatchlistEntry>[];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Watchlist'),
        actions: [
          IconButton(
            key: const ValueKey('watchlist-check-all'),
            tooltip: 'Check now',
            icon: _checking
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.fact_check_outlined),
            onPressed: _checking || entries.isEmpty ? null : _checkAll,
          ),
        ],
      ),
      body: state.isLoading && entries.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : entries.isEmpty
          ? EmptyState(
              title: state.hasError
                  ? 'Watchlist unavailable'
                  : 'Watchlist is empty',
              message: state.hasError
                  ? 'The saved watchlist could not be loaded.'
                  : 'Long press a series, or open it and tap the bookmark.',
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: entries.length,
              separatorBuilder: (context, index) => const Divider(height: 1),
              itemBuilder: (context, index) => _WatchlistTile(
                entry: entries[index],
                onRemove: () => ref
                    .read(watchlistControllerProvider.notifier)
                    .toggle(entries[index].anime),
                onRelink: () => _relink(entries[index]),
                onCheck: () => _checkOne(entries[index]),
                onToggleAuto: () => ref
                    .read(watchlistControllerProvider.notifier)
                    .toggleAutoDownload(entries[index]),
                onReset: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: const Text('Reset episode history?'),
                      content: const Text(
                        'Deleted episodes may be downloaded again on the '
                        'next check.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dialogContext).pop(false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.of(dialogContext).pop(true),
                          child: const Text('Reset'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed == true) {
                    await ref
                        .read(watchlistControllerProvider.notifier)
                        .resetHistory(entries[index]);
                  }
                },
              ),
            ),
    );
  }
}

class _WatchlistTile extends StatelessWidget {
  const _WatchlistTile({
    required this.entry,
    required this.onRemove,
    required this.onRelink,
    required this.onCheck,
    required this.onToggleAuto,
    required this.onReset,
  });

  final WatchlistEntry entry;
  final Future<bool> Function() onRemove;
  final VoidCallback onRelink;
  final Future<void> Function() onCheck;
  final Future<void> Function() onToggleAuto;
  final Future<void> Function() onReset;

  @override
  Widget build(BuildContext context) {
    final anime = entry.anime;
    final meta = [
      if (anime.year != null) '${anime.year}',
      if (anime.type != null) anime.type!,
      if (anime.episodeCount != null) '${anime.episodeCount} ep',
      '${entry.downloadedEpisodeNumbers.length} saved',
      if (entry.check.autoDownload) 'auto-check on',
      if (entry.lastCheckedAt != null)
        'checked ${_timeAgo(entry.lastCheckedAt!)}',
    ].join(' \u00b7 ');

    return ListTile(
      key: ValueKey('watchlist-${anime.sessionId}'),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => AnimeDetailScreen(anime: anime),
        ),
      ),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 48,
          height: 68,
          child: AnimePoster(url: anime.posterUrl, title: anime.title),
        ),
      ),
      title: Text(anime.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(meta, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: PopupMenuButton<String>(
        key: ValueKey('watchlist-menu-${anime.sessionId}'),
        tooltip: 'Watchlist actions',
        onSelected: (action) {
          switch (action) {
            case 'check':
              onCheck();
            case 'auto':
              onToggleAuto();
            case 'reset':
              onReset();
            case 'relink':
              onRelink();
            case 'remove':
              onRemove();
          }
        },
        itemBuilder: (context) => [
          const PopupMenuItem(value: 'check', child: Text('Check now')),
          PopupMenuItem(
            value: 'auto',
            child: Text(
              entry.check.autoDownload
                  ? 'Turn auto-check off'
                  : 'Turn auto-check on',
            ),
          ),
          const PopupMenuItem(value: 'reset', child: Text('Reset history')),
          const PopupMenuItem(value: 'relink', child: Text('Relink session')),
          const PopupMenuItem(value: 'remove', child: Text('Remove')),
        ],
      ),
    );
  }
}
