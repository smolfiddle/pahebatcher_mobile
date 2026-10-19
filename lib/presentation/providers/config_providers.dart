import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/config_repository.dart';
import '../../domain/models/app_config.dart';

final configRepositoryProvider = Provider<ConfigRepository>((ref) {
  return ConfigRepository(log: DebugLog.toConsole);
});

final configControllerProvider =
    StateNotifierProvider<ConfigController, AsyncValue<AppConfig>>((ref) {
      return ConfigController(ref.watch(configRepositoryProvider));
    });

class ConfigController extends StateNotifier<AsyncValue<AppConfig>> {
  ConfigController(this._repository) : super(const AsyncValue.loading()) {
    _load();
  }

  final ConfigRepository _repository;

  Future<void> _load() async {
    final config = await _repository.load();
    if (!mounted) return;
    state = AsyncValue.data(config);
  }

  Future<void> update(AppConfig Function(AppConfig current) transform) async {
    final current = state.valueOrNull ?? const AppConfig();
    final next = transform(current);
    state = AsyncValue.data(next);
    await _repository.save(next);
  }
}
