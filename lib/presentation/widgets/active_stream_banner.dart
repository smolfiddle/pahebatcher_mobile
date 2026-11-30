import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/stream_providers.dart';

/// Compact banner for the one active external-player stream. Shows the
/// episode and offers a single Stop action that tears down the proxy and the
/// mediaPlayback keep-alive service (2026-12-01).
class ActiveStreamBanner extends ConsumerWidget {
  const ActiveStreamBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stream = ref.watch(activeStreamProvider).valueOrNull;
    if (stream == null) return const SizedBox.shrink();
    final title = stream.title?.trim();
    final label = title == null || title.isEmpty
        ? 'Streaming to mpv'
        : 'Streaming: $title';
    return Material(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: SafeArea(
        top: false,
        child: ListTile(
          dense: true,
          leading: const Icon(Icons.play_circle_outline),
          title: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            stream.audio.label.toUpperCase(),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          trailing: IconButton(
            key: const ValueKey('stop-stream'),
            tooltip: 'Stop stream',
            icon: const Icon(Icons.stop_circle_outlined),
            onPressed: () => ref.read(streamSessionProvider).stop(),
          ),
        ),
      ),
    );
  }
}
