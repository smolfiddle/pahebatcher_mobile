import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/http/pahe_transport.dart';
import '../../services/local_poster.dart';
import 'config_providers.dart';
import 'network_providers.dart';

/// Loads poster images through the site transport abstraction. Cloudflare
/// challenges image hosts for plain HTTP clients, so bytes come from the
/// browser engine. Results are cached in memory; failures return `null` so
/// the UI can show a placeholder.
class PosterLoader {
  PosterLoader(this._transport, {int? maxBytes})
    : _maxBytes = maxBytes ?? _defaultMaxBytes;

  final PaheTransport _transport;
  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inflight = {};
  static const _maxEntries = 96;

  /// Byte budget (swarm A4-12): the entry cap alone let memory grow without
  /// bound when posters were large. Eviction is LRU by insertion order —
  /// a hit re-inserts at the newest end.
  static const _defaultMaxBytes = 16 * 1024 * 1024;
  final int _maxBytes;
  int _cacheBytes = 0;

  Future<Uint8List?> load(String url) {
    final cached = _cache.remove(url);
    if (cached != null) {
      _cache[url] = cached; // refresh recency
      return Future.value(cached);
    }

    final pending = _inflight[url];
    if (pending != null) return pending;

    final future = _load(url);
    _inflight[url] = future;
    return future.whenComplete(() => _inflight.remove(url));
  }

  Future<Uint8List?> _load(String url) async {
    try {
      final bytes = await _transport.getImageBytes(Uri.parse(url));
      final replaced = _cache.remove(url);
      if (replaced != null) _cacheBytes -= replaced.length;
      _cache[url] = bytes;
      _cacheBytes += bytes.length;
      while (_cache.isNotEmpty &&
          (_cache.length > _maxEntries || _cacheBytes > _maxBytes)) {
        final eldest = _cache.keys.first;
        _cacheBytes -= _cache.remove(eldest)!.length;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }
}

final posterLoaderProvider = Provider<PosterLoader>((ref) {
  return PosterLoader(ref.watch(siteTransportProvider));
});

final localPosterResolverProvider = FutureProvider<LocalPosterResolver>((
  ref,
) async {
  // Same library-root decision as the download repository: configured
  // outputDir, otherwise the app-specific external pahebatcher directory.
  // Selects ONLY outputDir (swarm A4-12) so any other config change no
  // longer rebuilds the resolver identity.
  final configured = ref
      .watch(
        configControllerProvider.select(
          (value) => value.valueOrNull?.outputDir ?? '',
        ),
      )
      .trim();
  final roots = <Directory>[];
  if (configured.isNotEmpty) {
    roots.add(Directory(configured));
  } else {
    final external = await getExternalStorageDirectory();
    final support = await getApplicationSupportDirectory();
    roots.add(Directory(p.join(external?.path ?? support.path, 'pahebatcher')));
  }
  return LocalPosterResolver(libraryRoots: roots);
});
