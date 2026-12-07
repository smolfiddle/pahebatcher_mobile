import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/poster_providers.dart';

/// Poster image backed by the copy already in the series folder, with a
/// WebView network fallback and a text placeholder when both fail. Tapping an
/// expanded poster opens a full-screen viewer (2026-12-01).
class AnimePoster extends ConsumerStatefulWidget {
  const AnimePoster({
    super.key,
    required this.url,
    required this.title,
    this.fit = BoxFit.cover,
    this.expanded = false,
  });

  final String? url;
  final String title;
  final BoxFit fit;

  /// When true the image is tappable and opens a full-screen viewer.
  final bool expanded;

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
    if (oldWidget.url != widget.url || oldWidget.title != widget.title) {
      _future = _startLoad();
    }
  }

  Future<Uint8List?> _startLoad() async {
    final resolver = await ref.read(localPosterResolverProvider.future);
    final local = await resolver.read(widget.title);
    if (local != null) return local;
    final url = widget.url;
    if (url == null || url.isEmpty) return null;
    return ref.read(posterLoaderProvider).load(url);
  }

  void _openViewer(Uint8List bytes) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        child: Stack(
          children: [
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filled(
                key: const ValueKey('poster-viewer-close'),
                tooltip: 'Close poster',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
            ),
            Center(
              child: GestureDetector(
                onTap: () => Navigator.of(dialogContext).pop(),
                child: Semantics(
                  label: '${widget.title} poster, tap to close',
                  child: InteractiveViewer(
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.contain,
                      semanticLabel: widget.title,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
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
        // Loading is visually distinct from failure (swarm D3-10):
        // previously both rendered the title block, so grids flashed
        // titles then images and failures were indistinguishable.
        if (snapshot.connectionState != ConnectionState.done) {
          return Container(
            color: theme.colorScheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Semantics(
              label: 'Loading poster for ${widget.title}',
              child: const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final bytes = snapshot.data;
        if (bytes == null) return fallback;
        final image = Image.memory(
          bytes,
          fit: widget.fit,
          width: double.infinity,
          // Decode bound (P6.5 PERF-11): posters were decoded at native
          // resolution (often 1000px+) for tiles that render at ~200px.
          cacheWidth: 480,
          gaplessPlayback: true,
          semanticLabel: widget.title,
          errorBuilder: (context, error, stackTrace) => fallback,
        );
        if (!widget.expanded) return image;
        return Semantics(
          button: true,
          label: 'Expand poster for ${widget.title}',
          child: GestureDetector(onTap: () => _openViewer(bytes), child: image),
        );
      },
    );
  }
}
