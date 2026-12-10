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
  AudioVariant audio, {
  String? edition,
}) => DownloadTask.buildDedupeKey(
  animeSessionId,
  episodeNumber,
  audio,
  edition: edition,
);

/// Library-identity key for badge lookup (swarm C1-16): session IDs rotate,
/// so the presentation index must key by the same identity the repository
/// dedupes on, or completed badges vanish after rotation.
String episodeLibraryKey(
  String title,
  int episodeNumber,
  AudioVariant audio, {
  String? edition,
}) =>
    DownloadTask.buildLibraryKey(title, episodeNumber, audio, edition: edition);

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
  // One-shot read (P6.5 PERF-01): watching the config provider here rebuilt
  // this provider — and disposed the running repository, deleting in-flight
  // segment stores — on every settings change. Runtime knobs (quality,
  // concurrency, retry) are read live through the settings closure below;
  // structural paths (outputDir, publish target) require an app restart.
  final config =
      ref.read(configControllerProvider).valueOrNull ?? const AppConfig();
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
    findPublished: configured.isEmpty ? const DownloadDestination().find : null,
    posterBytes: (url) => ref.read(posterLoaderProvider).load(url),
  );

  final service = ref.watch(downloadNotificationServiceProvider);
  DownloadNotificationService.onAction = (action) async {
    switch (action) {
      case DownloadNotificationAction.pauseAll:
        await repository.pauseAll();
      case DownloadNotificationAction.resumeAll:
        await repository.resumeAll();
      case DownloadNotificationAction.stop:
        await repository.pauseAll();
    }
  };

  // Service lifetime follows runnable work (decision D6, defect D-14): a
  // queue of only paused/failed/completed tasks must not hold the
  // foreground service. One owner only: this subscription.
  var serviceRunning = false;
  var lastNotificationText = '';
  // Restore BEFORE subscribing and seed from the restored state
  // (2026-12-10): the C1-04 seeding flag ran on the pre-restore empty
  // snapshot emitted synchronously by watchTasks(), so restore()'s
  // emission then looked like live transitions and re-notified every
  // historical completion on every launch. Only live transitions notify.
  await repository.restore();
  final completedIds = <String>{
    for (final task in repository.tasks)
      if (task.state == TaskState.completed) task.taskId,
  };
  final subscription = repository.watchTasks().listen((tasks) {
    for (final task in newlyCompleted(tasks, completedIds)) {
      unawaited(
        DownloadNotificationService.showCompletion(
          'Download complete',
          'E${task.episodeNumber.toString().padLeft(3, '0')} '
              '${task.animeTitle}',
          taskId: task.taskId,
        ),
      );
    }
    final runnable = tasks.any((task) => task.isRunnable);
    final text = DownloadNotificationService.describe(tasks);
    if (!runnable) {
      if (serviceRunning) {
        serviceRunning = false;
        lastNotificationText = '';
        unawaited(service.stop());
      }
      return;
    }
    // Fast path (P6.5 PERF-07): with the service known-running and an
    // unchanged aggregate text, skip the isRunningService method-channel
    // round trip that ensureRunning performs before its own text compare.
    // Only a CONFIRMED start marks the service running (swarm C1-15);
    // otherwise the next emission retries instead of wedging on the
    // fast-path with no foreground service behind it.
    if (serviceRunning && text == lastNotificationText) return;
    unawaited(
      service.ensureRunning(text).then((started) {
        if (started) {
          serviceRunning = true;
          lastNotificationText = text;
        }
      }),
    );
  });
  ref.onDispose(() {
    DownloadNotificationService.onAction = null;
    unawaited(subscription.cancel());
    unawaited(service.stop());
    unawaited(repository.dispose());
  });

  return repository;
});

/// Tasks in [tasks] that newly completed since the last call, updating
/// [knownCompletedIds] to exactly the completed set in [tasks]. Callers
/// seed [knownCompletedIds] from restored state so historical completions
/// never notify; only live queued/active → completed transitions do.
List<DownloadTask> newlyCompleted(
  List<DownloadTask> tasks,
  Set<String> knownCompletedIds,
) {
  final fresh = <DownloadTask>[];
  final present = <String>{};
  for (final task in tasks) {
    if (task.state != TaskState.completed) continue;
    present.add(task.taskId);
    if (!knownCompletedIds.contains(task.taskId)) fresh.add(task);
  }
  knownCompletedIds
    ..removeWhere((id) => !present.contains(id))
    ..addAll(present);
  return fresh;
}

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
    final key = episodeLibraryKey(
      task.animeTitle,
      task.episodeNumber,
      task.audio,
      edition: task.edition,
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
