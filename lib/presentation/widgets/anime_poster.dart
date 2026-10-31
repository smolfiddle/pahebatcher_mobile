import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/poster_providers.dart';

/// Poster image backed by the WebView transport, with a text placeholder for
/// missing or failed images.
class AnimePoster extends ConsumerStatefulWidget {
  const AnimePoster({
    super.key,
    required this.url,
    required this.title,
    this.fit = BoxFit.cover,
  });

  final String? url;
  final String title;
  final BoxFit fit;

  @override
  ConsumerState<AnimePoster> createState() => _AnimePosterState();
}

class _AnimePosterState extends ConsumerState<AnimePoster> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _future = _startLoad();
  }

  @override
  void didUpdateWidget(AnimePoster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _future = _startLoad();
    }
  }

  Future<Uint8List?>? _startLoad() {
    final url = widget.url;
    if (url == null || url.isEmpty) return null;
    return ref.read(posterLoaderProvider).load(url);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fallback = Container(
      color: theme.colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(8),
      child: Text(
        widget.title,
        textAlign: TextAlign.center,
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
    );

    final future = _future;
    if (future == null) return fallback;

    return FutureBuilder<Uint8List?>(
      future: future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null) return fallback;
        return Image.memory(
          bytes,
          fit: widget.fit,
          width: double.infinity,
          // Decode bound (P6.5 PERF-11): posters were decoded at native
          // resolution (often 1000px+) for tiles that render at ~200px.
          cacheWidth: 480,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => fallback,
        );
      },
    );
  }
}
