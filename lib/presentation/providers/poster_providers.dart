import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/http/pahe_transport.dart';
import '../../services/local_poster.dart';
import 'network_providers.dart';

/// Loads poster images through the site transport abstraction. Cloudflare
/// challenges image hosts for plain HTTP clients, so bytes come from the
/// browser engine. Results are cached in memory; failures return `null` so
/// the UI can show a placeholder.
class PosterLoader {
  PosterLoader(this._transport);

  final PaheTransport _transport;
  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inflight = {};
  static const _maxEntries = 96;

  Future<Uint8List?> load(String url) {
    final cached = _cache[url];
    if (cached != null) return Future.value(cached);

    final pending = _inflight[url];
    if (pending != null) return pending;

    final future = _load(url);
    _inflight[url] = future;
    return future.whenComplete(() => _inflight.remove(url));
  }

  Future<Uint8List?> _load(String url) async {
    try {
      final bytes = await _transport.getImageBytes(Uri.parse(url));
      _cache[url] = bytes;
      if (_cache.length > _maxEntries) {
        _cache.remove(_cache.keys.first);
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

final localPosterResolverProvider = Provider<LocalPosterResolver>((ref) {
  return const LocalPosterResolver();
});
