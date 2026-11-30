import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/cache/ttl_cache.dart';
import '../../data/http/pahe_http_client.dart';
import '../../data/http/webview_fetch_transport.dart';
import '../../data/repositories/animepahe_repository.dart';
import '../../data/repositories/clearance_store.dart';
import '../../data/repositories/cloudflare_repository.dart';
import '../../domain/models/anime.dart';
import 'config_providers.dart';

final clearanceStoreProvider = Provider<ClearanceStore>((ref) {
  return SecureClearanceStore();
});

final cloudflareRepositoryProvider = Provider<KeystoreCloudflareRepository>((
  ref,
) {
  return KeystoreCloudflareRepository(
    store: ref.watch(clearanceStoreProvider),
    clearanceTtl: () =>
        ref.read(configControllerProvider).valueOrNull?.clearanceTtl ??
        const Duration(hours: 24),
  );
});

final siteTransportProvider = Provider<WebViewFetchTransport>((ref) {
  final clearance = ref.watch(cloudflareRepositoryProvider);
  final transport = WebViewFetchTransport(clearance: clearance);
  ref.onDispose(transport.dispose);
  return transport;
});

final httpClientProvider = Provider<PaheHttpClient>((ref) {
  return PaheHttpClient(
    clearance: ref.watch(cloudflareRepositoryProvider),
    siteTransport: ref.watch(siteTransportProvider),
  );
});

final clearanceBootstrapProvider = FutureProvider<void>((ref) async {
  await ref.watch(cloudflareRepositoryProvider).current();
});

/// True once the bootstrap has loaded a still-valid clearance. Watches the
/// bootstrap so the startup gate does not flicker before secure storage read.
final clearanceValidProvider = Provider<bool>((ref) {
  ref.watch(clearanceBootstrapProvider);
  return ref.watch(cloudflareRepositoryProvider).hasValidClearance;
});

final searchCacheProvider = Provider<TtlCache<String, List<Anime>>>((ref) {
  return TtlCache(
    ttl: const Duration(minutes: 15),
    // Live TTL (P6.5 ARCH-15): the previous read-snapshot froze the TTL at
    // first access, so settings changes never applied until restart.
    ttlOverride: () =>
        ref.read(configControllerProvider).valueOrNull?.cacheTtl ??
        const Duration(minutes: 15),
  );
});

final animePaheRepositoryProvider = Provider<AnimePaheRepository>((ref) {
  return DefaultAnimePaheRepository(
    http: ref.watch(httpClientProvider),
    searchCache: ref.watch(searchCacheProvider),
  );
});
