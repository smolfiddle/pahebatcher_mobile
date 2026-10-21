import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/watchlist_entry.dart';
import '../providers/watchlist_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/empty_state.dart';
import 'anime_detail_screen.dart';

class WatchlistScreen extends ConsumerWidget {
  const WatchlistScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(watchlistControllerProvider);
    final entries = state.valueOrNull ?? const <WatchlistEntry>[];

    return Scaffold(
      appBar: AppBar(title: const Text('Watchlist')),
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
                onRelink: () => _relink(context, ref, entries[index]),
              ),
            ),
    );
  }

  Future<void> _relink(
    BuildContext context,
    WidgetRef ref,
    WatchlistEntry entry,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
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
              Text('Searching for new session\u2026'),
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
      messenger.showSnackBar(
        SnackBar(content: Text('Relink failed: $error')),
      );
    } finally {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }
}

class _WatchlistTile extends StatelessWidget {
  const _WatchlistTile({
    required this.entry,
    required this.onRemove,
    required this.onRelink,
  });

  final WatchlistEntry entry;
  final Future<bool> Function() onRemove;
  final VoidCallback onRelink;

  @override
  Widget build(BuildContext context) {
    final anime = entry.anime;
    final meta = [
      if (anime.year != null) '${anime.year}',
      if (anime.type != null) anime.type!,
      if (anime.episodeCount != null) '${anime.episodeCount} ep',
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
      subtitle: meta.isEmpty ? null : Text(meta),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: ValueKey('watchlist-relink-${anime.sessionId}'),
            tooltip: 'Find new session',
            icon: const Icon(Icons.link),
            onPressed: onRelink,
          ),
          IconButton(
            key: ValueKey('watchlist-remove-${anime.sessionId}'),
            tooltip: 'Remove from Watchlist',
            icon: const Icon(Icons.bookmark_remove_outlined),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              try {
                await onRemove();
              } on Object catch (error) {
                messenger.showSnackBar(
                  SnackBar(content: Text('Watchlist failed: $error')),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}
