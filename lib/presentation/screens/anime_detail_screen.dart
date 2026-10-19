import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/anime.dart';
import '../providers/anime_detail_providers.dart';
import '../widgets/error_view.dart';

class AnimeDetailScreen extends ConsumerWidget {
  const AnimeDetailScreen({super.key, required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(animeDetailControllerProvider(anime.sessionId));
    final controller = ref.read(
      animeDetailControllerProvider(anime.sessionId).notifier,
    );

    return Scaffold(
      appBar: AppBar(title: Text(anime.title)),
      body: _body(state, controller),
    );
  }

  Widget _body(AnimeDetailState state, AnimeDetailController controller) {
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
        _Header(anime: anime, detail: detail),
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
                return _ReleaseTile(release: releases[index]);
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
              child: anime.posterUrl == null
                  ? Container(color: theme.colorScheme.surfaceContainerHighest)
                  : Image.network(
                      anime.posterUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                      ),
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

class _ReleaseTile extends StatelessWidget {
  const _ReleaseTile({required this.release});

  final AnimeRelease release;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = [
      if (release.fansub != null && release.fansub!.isNotEmpty)
        release.fansub!,
      release.audio.label.toUpperCase(),
    ].join(' \u00b7 ');

    return ListTile(
      key: ValueKey('release-${release.sessionId}'),
      leading: CircleAvatar(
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
          IconButton(
            tooltip: 'Downloads arrive in Phase 3',
            icon: const Icon(Icons.download_outlined),
            onPressed: null,
          ),
          IconButton(
            tooltip: 'Player arrives in Phase 4',
            icon: const Icon(Icons.play_circle_outline),
            onPressed: null,
          ),
        ],
      ),
    );
  }
}
