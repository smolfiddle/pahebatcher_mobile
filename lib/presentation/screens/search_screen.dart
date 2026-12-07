import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../providers/search_providers.dart';
import '../providers/watchlist_providers.dart';
import '../widgets/anime_poster.dart';
import '../widgets/app_logo.dart';
import '../widgets/empty_state.dart';
import '../widgets/error_view.dart';
import 'anime_detail_screen.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _queryController = TextEditingController();

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  void _searchFor(String query) {
    _queryController.text = query;
    _queryController.selection = TextSelection.collapsed(offset: query.length);
    ref.read(searchControllerProvider.notifier).onQueryChanged(query);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(searchControllerProvider);
    final controller = ref.read(searchControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Search')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              key: const ValueKey('search-field'),
              controller: _queryController,
              onChanged: controller.onQueryChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search AnimePahe',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: state.query.isEmpty
                    ? null
                    : IconButton(
                        key: const ValueKey('search-clear'),
                        tooltip: 'Clear',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _queryController.clear();
                          controller.onQueryChanged('');
                        },
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
            ),
          ),
          if (state.loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _body(state, controller)),
        ],
      ),
    );
  }

  Widget _body(SearchState state, SearchQueryController controller) {
    if (state.error != null) {
      return ErrorView(error: state.error!, onRetry: controller.retry);
    }
    if (state.isIdle) {
      final recent = ref.watch(recentSearchesProvider);
      if (recent.isEmpty) {
        return const EmptyState(
          title: 'Search AnimePahe',
          message:
              'Type a title to find a series, then open it to browse '
              'episodes.',
        );
      }
      return _RecentSearches(
        recent: recent,
        onSearch: _searchFor,
        onRemove: (query) {
          ref.read(recentSearchesProvider.notifier).remove(query);
        },
        onClear: () {
          ref.read(recentSearchesProvider.notifier).clear();
        },
      );
    }
    final results = state.results;
    if (results == null) {
      return state.loading
          ? const Center(child: CircularProgressIndicator())
          : const SizedBox.shrink();
    }
    if (results.isEmpty) {
      return EmptyState(
        title: 'No results',
        message: 'Nothing matched "${state.query}". Try another title.',
      );
    }
    return _ResultGrid(results: results);
  }
}

class _RecentSearches extends StatelessWidget {
  const _RecentSearches({
    required this.recent,
    required this.onSearch,
    required this.onRemove,
    required this.onClear,
  });

  final List<String> recent;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      key: const ValueKey('recent-searches'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        Row(
          children: [
            Text('Recent searches', style: theme.textTheme.titleMedium),
            const Spacer(),
            TextButton.icon(
              key: const ValueKey('recent-searches-clear'),
              onPressed: onClear,
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: const Text('Clear'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final query in recent)
              InputChip(
                key: ValueKey('recent-search-$query'),
                label: Text(query),
                onSelected: (_) => onSearch(query),
                onDeleted: () => onRemove(query),
                deleteButtonTooltipMessage: 'Remove $query',
              ),
          ],
        ),
        const SizedBox(height: 28),
        const Opacity(
          opacity: 0.85,
          child: AppLogo(height: 96, semanticLabel: 'PaheBatcher'),
        ),
        const SizedBox(height: 20),
        Text(
          'Search AnimePahe',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          'Type a title to find a series, then open it to browse episodes.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _ResultGrid extends StatelessWidget {
  const _ResultGrid({required this.results});

  final List<Anime> results;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth > 640
            ? 4
            : constraints.maxWidth > 420
            ? 3
            : 2;
        return GridView.builder(
          padding: const EdgeInsets.all(12),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            childAspectRatio: 0.55,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemCount: results.length,
          itemBuilder: (context, index) => _AnimeCard(anime: results[index]),
        );
      },
    );
  }
}

class _AnimeCard extends ConsumerWidget {
  const _AnimeCard({required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final saved =
        ref
            .watch(watchlistControllerProvider)
            .valueOrNull
            ?.any((entry) => entry.matches(anime)) ??
        false;
    final meta = [
      if (anime.year != null) '${anime.year}',
      if (anime.type != null) anime.type!,
      if (anime.episodeCount != null) '${anime.episodeCount} ep',
    ].join(' \u00b7 ');

    return InkWell(
      key: ValueKey('anime-card-${anime.sessionId}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => AnimeDetailScreen(anime: anime),
        ),
      ),
      onLongPress: () => _toggleWatchlist(context, ref),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: AnimePoster(url: anime.posterUrl, title: anime.title),
                ),
                // Visible bookmark affordance (swarm D3-07): watchlist-add
                // was long-press-only, which most users never discover.
                Positioned(
                  top: 2,
                  right: 2,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: IconButton(
                      key: ValueKey('watchlist-button-${anime.sessionId}'),
                      tooltip: saved
                          ? 'Remove from Watchlist'
                          : 'Add to Watchlist',
                      icon: Icon(
                        saved ? Icons.bookmark : Icons.bookmark_border,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: const EdgeInsets.all(6),
                      onPressed: () => _toggleWatchlist(context, ref),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            anime.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall,
          ),
          if (meta.isNotEmpty)
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _toggleWatchlist(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final added = await ref
          .read(watchlistControllerProvider.notifier)
          .toggle(anime);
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
          content: Text(
            error is AppException
                ? 'Watchlist failed: ${error.message}'
                : 'Watchlist failed. Please try again.',
          ),
        ),
      );
    }
  }
}
