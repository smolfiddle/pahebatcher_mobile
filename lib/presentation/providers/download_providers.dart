import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/download/hls_engine.dart';
import '../../data/repositories/download_repository.dart';
import '../../data/storage/task_registry.dart';
import '../../domain/models/app_config.dart';
import '../../domain/models/download_task.dart';
import '../../services/download_destination.dart';
import '../../services/download_notification_service.dart';
import '../../services/external_player.dart';
import 'config_providers.dart';
import 'network_providers.dart';
import 'poster_providers.dart';

DownloadSettings settingsFromConfig(AppConfig config) => DownloadSettings(
  qualityLabel: config.quality.label,
  maxParallel: config.maxParallel,
  hlsWorkers: config.hlsWorkers,
  resolveAhead: config.resolveAhead,
  autoRetry: config.autoRetry,
  keepTemp: config.keepTemp,
);

/// Badge/lookup key for one episode rendition (FR-4.4).
/// Delegates to [DownloadTask.buildDedupeKey] for a single source of truth.
String episodeDownloadKey(
  String animeSessionId,
  int episodeNumber,
  AudioVariant audio,
) => DownloadTask.buildDedupeKey(animeSessionId, episodeNumber, audio);

final downloadNotificationServiceProvider =
    Provider<DownloadNotificationService>((ref) {
      return DownloadNotificationService();
    });

final externalPlayerProvider = Provider<ExternalPlayer>((ref) {
  return const ExternalPlayer();
});

/// Builds the download engine, restores persisted tasks and keeps the
/// foreground service in sync with the queue (spec 8.3 amendment).
final downloadRepositoryProvider = FutureProvider<DownloadRepository>((
  ref,
) async {
  final configAsync = ref.watch(configControllerProvider);
  final config = configAsync.valueOrNull ?? const AppConfig();
  final support = await getApplicationSupportDirectory();
  final tasksRoot = Directory(p.join(support.path, 'download_tasks'));
  await tasksRoot.create(recursive: true);

  Directory libraryRoot;
  final configured = config.outputDir.trim();
  if (configured.isNotEmpty) {
    libraryRoot = Directory(configured);
  } else {
    final external = await getExternalStorageDirectory();
    libraryRoot = Directory(
      p.join(external?.path ?? support.path, 'pahebatcher'),
    );
  }
  await libraryRoot.create(recursive: true);

  final repository = DefaultDownloadRepository(
    animePahe: ref.watch(animePaheRepositoryProvider),
    engine: HlsEngine(http: ref.watch(httpClientProvider)),
    registry: TaskRegistry(root: tasksRoot),
    tasksRoot: tasksRoot,
    libraryRoot: libraryRoot,
    settings: () => settingsFromConfig(
      ref.read(configControllerProvider).valueOrNull ?? const AppConfig(),
    ),
    // Default output goes to the public Download/PaheBatcher folder. A
    // configured outputDir keeps the legacy app-private behaviour.
    publish: configured.isEmpty ? const DownloadDestination().publish : null,
    posterBytes: (url) => ref.read(posterLoaderProvider).load(url),
  );

  final service = ref.watch(downloadNotificationServiceProvider);

  // Service lifetime follows runnable work (decision D6, defect D-14): a
  // queue of only paused/failed/completed tasks must not hold the
  // foreground service. One owner only: this subscription.
  var serviceRunning = false;
  final subscription = repository.watchTasks().listen((tasks) {
    final runnable = tasks.any((task) => task.isRunnable);
    if (runnable && !serviceRunning) {
      serviceRunning = true;
      unawaited(
        service.ensureRunning(DownloadNotificationService.describe(tasks)),
      );
    } else if (runnable) {
      unawaited(
        service.ensureRunning(DownloadNotificationService.describe(tasks)),
      );
    } else if (serviceRunning) {
      serviceRunning = false;
      unawaited(service.stop());
    }
  });
  ref.onDispose(() {
    unawaited(subscription.cancel());
    unawaited(service.stop());
    unawaited(repository.dispose());
  });

  await repository.restore();
  return repository;
});

final downloadsProvider = StreamProvider<List<DownloadTask>>((ref) async* {
  final repository = await ref.watch(downloadRepositoryProvider.future);
  yield* repository.watchTasks();
});

/// Task lookup for completed badges and per-episode actions (FR-4.4).
/// When duplicate keys exist (legacy data), the newest non-terminal task wins
/// so the badge never shows a stale state under an active run (audit N8).
final downloadTaskIndexProvider = Provider<Map<String, DownloadTask>>((ref) {
  final tasks =
      ref.watch(downloadsProvider).valueOrNull ?? const <DownloadTask>[];
  final index = <String, DownloadTask>{};
  for (final task in tasks) {
    final key = episodeDownloadKey(
      task.animeSessionId,
      task.episodeNumber,
      task.audio,
    );
    final existing = index[key];
    if (existing == null) {
      index[key] = task;
      continue;
    }
    if (existing.isTerminal && !task.isTerminal) {
      index[key] = task;
    }
  }
  return index;
});
