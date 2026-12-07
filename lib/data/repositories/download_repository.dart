import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:lm_video_download/lm_video_download.dart';
import 'package:path/path.dart' as p;

import '../../domain/errors.dart';
import '../../domain/hosts.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/enqueue_outcome.dart';
import '../../domain/models/stream_info.dart';
import '../../domain/title_key.dart';
import '../../services/download_destination.dart';
import '../download/hls_engine.dart';
import '../http/pahe_http_client.dart';
import '../storage/segment_store.dart';
import '../storage/task_registry.dart';
import 'animepahe_repository.dart';

// EnqueueOutcome/EnqueueStatus live in the domain layer (swarm A4-10);
// re-exported so existing data-layer imports keep working.
export '../../domain/models/enqueue_outcome.dart'
    show EnqueueOutcome, EnqueueStatus;

/// Contract from the specification (Appendix C), extended with task listing,
/// state streams and outcome-aware enqueue the downloads UI needs.
abstract class DownloadRepository {
  Future<EnqueueOutcome> enqueue(
    Anime anime,
    AnimeRelease release, {
    String? qualityLabel,
  });

  /// Batch enqueue with a single persistence pass and emission (P6.5
  /// PERF-09). Returns one outcome per release, in order.
  Future<List<EnqueueOutcome>> enqueueMany(
    Anime anime,
    List<AnimeRelease> releases, {
    String? qualityLabel,
  });

  List<DownloadTask> get tasks;

  /// True while the user has held the whole queue (new tasks are created
  /// paused). Page-level auto-retry must not release that hold.
  bool get queuePaused;

  Stream<List<DownloadTask>> watchTasks();

  Stream<DownloadTask> watchTask(String taskId);

  Future<void> pause(String taskId);

  Future<void> resume(String taskId);

  /// Pauses every non-terminal task and holds the whole queue: tasks queued
  /// while paused are created paused, and restore keeps them paused.
  Future<void> pauseAll();

  /// Resumes every paused task (not failed ones) and releases the queue hold.
  Future<void> resumeAll();

  /// Re-queues every failed task with a fresh auto-retry budget.
  Future<void> retryFailed();

  /// Scoped variants used by the series screen. A scoped retry must NOT
  /// release a queue-wide manual pause (2026-12-01 fix): only the explicit
  /// Resume all action releases the hold.
  Future<void> pauseMany(Iterable<String> taskIds);

  Future<void> resumeMany(Iterable<String> taskIds);

  Future<void> retryMany(Iterable<String> taskIds);

  Future<void> cancel(String taskId);

  /// Removes a task and, when it completed, its downloaded file.
  Future<void> delete(String taskId);

  /// Loads persisted tasks after a process restart. Tasks that were mid-flight
  /// are demoted to `paused` so the UI can offer resume (FR-5.8).
  Future<void> restore();

  /// Validates completed outputs against the filesystem. Tasks whose file was
  /// deleted outside the app are marked `failed`. Returns the number of tasks
  /// that changed state. [force] re-runs the stat pass even if restore() just
  /// validated (P6.5 PERF-10).
  Future<int> validateOutputs({bool force = false});

  Future<void> dispose();
}

class DownloadSettings {
  const DownloadSettings({
    required this.qualityLabel,
    required this.maxParallel,
    required this.hlsWorkers,
    required this.resolveAhead,
    required this.autoRetry,
    required this.keepTemp,
  });

  final String qualityLabel;
  final int maxParallel;
  final int hlsWorkers;
  final int resolveAhead;
  final bool autoRetry;
  final bool keepTemp;
}

typedef DownloadSettingsProvider = DownloadSettings Function();

typedef PublishFile =
    Future<Uri?> Function(
      File source, {
      required String folder,
      String mimeType,
      String? owner,
    });

typedef FindPublished =
    Future<PublishedDownload?> Function({
      required String folder,
      required String displayName,
    });

/// Deletes a published entry. When [owner] is supplied the native layer
/// refuses to delete an entry owned by a different task (2026-12-01 fix).
typedef DeletePublished = Future<bool> Function(Uri uri, {String? owner});

/// Identity of one admitted run (handoff section 5.4). A run may only mutate
/// state while its generation is current (INV-S12).
class RunToken {
  const RunToken({
    required this.taskId,
    required this.generation,
    required this.cancel,
  });

  final String taskId;
  final int generation;
  final CancelToken cancel;
}

class DefaultDownloadRepository implements DownloadRepository {
  DefaultDownloadRepository({
    required AnimePaheRepository animePahe,
    required HlsEngine engine,
    required TaskRegistry registry,
    required Directory tasksRoot,
    required Directory libraryRoot,
    required DownloadSettingsProvider settings,
    Future<void> Function(List<File> segmentFiles, File output)? remux,
    PublishFile? publish,
    FindPublished? findPublished,
    Future<Uint8List?> Function(String url)? posterBytes,
    DeletePublished? deletePublished,
    Future<void> Function(Duration)? sleep,
    Random? random,
    DateTime Function()? clock,
  }) : _animePahe = animePahe,
       _engine = engine,
       _registry = registry,
       _tasksRoot = tasksRoot,
       _libraryRoot = libraryRoot,
       _settings = settings,
       _remux = remux ?? _remuxFilesInIsolate,
       _publish = publish,
       _findPublished = findPublished,
       _posterBytes = posterBytes,
       _deletePublished =
           deletePublished ?? const DownloadDestination().deletePublished,
       _sleep = sleep ?? Future<void>.delayed,
       _random = random ?? Random(),
       _clock = clock ?? DateTime.now;

  /// File-based remux in an isolate (swarm C1-06): segment files are read
  /// and the MP4 is written inside the isolate, so neither the concatenated
  /// TS nor the MP4 bytes ever cross an isolate boundary or materialize on
  /// the main isolate. (The package remuxer itself is still bytes-in-memory
  /// inside the isolate; vendoring a streaming remuxer is the remaining
  /// step if device memory still binds on very long episodes.)
  static Future<void> _remuxFilesInIsolate(
    List<File> segmentFiles,
    File output,
  ) async {
    final paths = segmentFiles.map((file) => file.path).toList();
    final outputPath = output.path;
    await Isolate.run(() async {
      final builder = BytesBuilder(copy: false);
      for (final path in paths) {
        builder.add(await File(path).readAsBytes());
      }
      final mp4 = remuxTsToMp4(builder.takeBytes());
      final handle = await File(outputPath).open(mode: FileMode.write);
      try {
        await handle.writeFrom(mp4);
        await handle.flush();
      } finally {
        await handle.close();
      }
    });
  }

  final AnimePaheRepository _animePahe;
  final HlsEngine _engine;
  final TaskRegistry _registry;
  final Directory _tasksRoot;
  final Directory _libraryRoot;
  final DownloadSettingsProvider _settings;
  final Future<void> Function(List<File> segmentFiles, File output) _remux;
  final PublishFile? _publish;
  final FindPublished? _findPublished;
  final Future<Uint8List?> Function(String url)? _posterBytes;
  final DeletePublished _deletePublished;
  final Future<void> Function(Duration) _sleep;
  final Random _random;
  final DateTime Function() _clock;

  final Map<String, DownloadTask> _tasks = {};
  final Map<String, _Runtime> _runtime = {};
  final Map<String, SegmentStore> _stores = {};
  final Set<Future<void>> _prefetches = {};
  final Set<Future<void>> _runs = {};

  /// Serializes enqueue so two concurrent calls cannot both pass the dedupe
  /// scan before either inserts its task (swarm C1-01).
  Future<void> _enqueueChain = Future<void>.value();
  final Map<String, DateTime> _lastProgressEmit = {};
  final _controller = StreamController<List<DownloadTask>>.broadcast();
  bool _disposed = false;

  /// Queue-wide user pause (2026-11-03 downloads UX). Persisted through
  /// [TaskRegistry]: a paused queue must not resume itself after a restart.
  bool _queuePaused = false;

  @override
  bool get queuePaused => _queuePaused;

  // Scheduler state: admission is coalesced through one microtask (handoff
  // section 5.3) and never starts a runner inside a state transition.
  bool _scheduling = false;
  bool _scheduleAgain = false;
  int _nextSequence = 0;

  static final RetryPolicy _segmentRetry = RetryPolicy(
    attempts: 5,
    baseDelay: const Duration(seconds: 1),
    maxDelay: const Duration(seconds: 30),
    jitter: 0.2,
  );

  @override
  List<DownloadTask> get tasks {
    final list = _tasks.values.toList()
      ..sort((a, b) {
        final seq = (a.queueSequence ?? 1 << 62).compareTo(
          b.queueSequence ?? 1 << 62,
        );
        if (seq != 0) return seq;
        return a.taskId.compareTo(b.taskId);
      });
    return list;
  }

  @override
  Stream<List<DownloadTask>> watchTasks() {
    late StreamController<List<DownloadTask>> controller;
    StreamSubscription<List<DownloadTask>>? sub;
    controller = StreamController<List<DownloadTask>>(
      sync: true,
      onListen: () {
        // Attach the broadcast subscription synchronously at listen time so
        // no emission is lost between the snapshot and the subscription.
        sub = _controller.stream.listen(controller.add);
        controller.add(tasks);
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  @override
  Stream<DownloadTask> watchTask(String taskId) {
    final controller = StreamController<DownloadTask>.broadcast();
    StreamSubscription<List<DownloadTask>>? sub;
    controller.onListen = () {
      sub = _controller.stream.listen((_) {
        final task = _tasks[taskId];
        if (task != null && !controller.isClosed) {
          controller.add(task);
        }
      });
      // Defer initial state: sync add during onListen delivers before the
      // subscriber is registered and the event is lost.
      scheduleMicrotask(() {
        final current = _tasks[taskId];
        if (current != null && !controller.isClosed) {
          controller.add(current);
        }
      });
    };
    // Cancel the inner broadcast subscription (P6.5 PERF-12, N24): the
    // previous listener ran for the repository lifetime after each call.
    controller.onCancel = () => sub?.cancel();
    return controller.stream;
  }

  // ---- public lifecycle ----------------------------------------------------

  @override
  Future<EnqueueOutcome> enqueue(
    Anime anime,
    AnimeRelease release, {
    String? qualityLabel,
  }) async {
    final outcome = await _enqueueOne(
      anime,
      release,
      qualityLabel: qualityLabel,
    );
    await _persist();
    _emit();
    schedule();
    return outcome;
  }

  @override
  Future<List<EnqueueOutcome>> enqueueMany(
    Anime anime,
    List<AnimeRelease> releases, {
    String? qualityLabel,
  }) async {
    // One persist/emit/schedule for the whole batch (P6.5 PERF-09): the
    // previous per-episode enqueue made a 100-episode season pay 100 full
    // registry writes and 100 full-list emissions.
    final outcomes = <EnqueueOutcome>[];
    for (final release in releases) {
      outcomes.add(
        await _enqueueOne(anime, release, qualityLabel: qualityLabel),
      );
    }
    if (outcomes.isNotEmpty) {
      await _persist();
      _emit();
      schedule();
    }
    return outcomes;
  }

  /// Serialized entry point (swarm C1-01): the dedupe scan and the task
  /// insertion must be atomic with respect to other enqueues, otherwise two
  /// concurrent calls both pass the scan (it runs before the MediaStore
  /// probe await) and create duplicate tasks for one episode.
  Future<EnqueueOutcome> _enqueueOne(
    Anime anime,
    AnimeRelease release, {
    String? qualityLabel,
  }) {
    final result = _enqueueChain.then(
      (_) => _enqueueOneLocked(anime, release, qualityLabel: qualityLabel),
    );
    _enqueueChain = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<EnqueueOutcome> _enqueueOneLocked(
    Anime anime,
    AnimeRelease release, {
    String? qualityLabel,
  }) async {
    final settings = _settings();
    final quality = qualityLabel ?? settings.qualityLabel;
    final candidate = DownloadTask(
      taskId: _newTaskId(),
      animeSessionId: anime.sessionId,
      animeTitle: anime.title,
      posterUrl: anime.posterUrl,
      episodeNumber: release.number,
      episodeSessionId: release.sessionId,
      playUrl: release.playUrl,
      audio: release.audio,
      qualityLabel: quality,
      edition: release.edition,
      state: _queuePaused ? TaskState.paused : TaskState.queued,
      createdAt: _clock(),
      updatedAt: _clock(),
    );
    final key = candidate.dedupeKey;

    // One task per content key (INV-S7, decision D1/D2). Cancelled tasks do
    // not own the key: re-enqueueing after a cancel creates a fresh task.
    // Session IDs rotate on AnimePahe, so the library identity (sanitized
    // series title + episode + audio + edition, independent of the rotating
    // session ID) is evaluated across ALL matches, completed first: a
    // failed rotated-session task must never shadow a completed copy of the
    // same episode (swarm C1-02 — previously the first match won and the
    // episode re-downloaded in full).
    final libraryKey = _libraryKey(
      anime.title,
      release.number,
      release.audio,
      release.edition,
    );
    final libraryMatches = _tasks.values.where((task) {
      if (task.state == TaskState.cancelled) return false;
      return _libraryKey(
            task.animeTitle,
            task.episodeNumber,
            task.audio,
            task.edition,
          ) ==
          libraryKey;
    }).toList();
    final exactMatches = libraryMatches
        .where((task) => task.dedupeKey == key)
        .toList();

    DownloadTask? firstWhereOrNull(
      List<DownloadTask> tasks,
      bool Function(DownloadTask) test,
    ) {
      for (final task in tasks) {
        if (test(task)) return task;
      }
      return null;
    }

    final completed = firstWhereOrNull(
      libraryMatches,
      (task) => task.state == TaskState.completed,
    );
    if (completed != null) {
      return EnqueueOutcome(
        task: completed,
        status: EnqueueStatus.alreadyPresent,
        message: 'already downloaded at ${completed.qualityLabel}',
      );
    }
    final active =
        firstWhereOrNull(exactMatches, (task) => !task.isTerminal) ??
        firstWhereOrNull(libraryMatches, (task) => !task.isTerminal);
    if (active != null) {
      return EnqueueOutcome(
        task: active,
        status: EnqueueStatus.alreadyPresent,
        message: active.dedupeKey == key
            ? null
            : active.state == TaskState.paused
            ? 'already queued and paused'
            : 'already queued',
      );
    }
    // No completed or active copy: retarget a failed task (exact-session
    // first, else the most recently updated library match) at the fresh
    // release instead of creating a duplicate downloader.
    final failedLibrary =
        libraryMatches.where((task) => task.state == TaskState.failed).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final failed =
        firstWhereOrNull(
          exactMatches,
          (task) => task.state == TaskState.failed,
        ) ??
        (failedLibrary.isEmpty ? null : failedLibrary.first);
    if (failed != null) {
      final reactivated = _reactivateForRelease(
        failed,
        anime,
        release,
        settings: settings,
      );
      return EnqueueOutcome(
        task: reactivated,
        status: EnqueueStatus.reactivated,
        message: _queuePaused ? 'downloads are paused' : null,
      );
    }

    // The registry can be missing (fresh install / restored backup) while the
    // public file is still there. Never download it again or overwrite it.
    final findPublished = _findPublished;
    if (findPublished != null && _publish != null) {
      try {
        final found = await findPublished(
          folder: _sanitize(anime.title),
          displayName: _episodeFileName(
            release.number,
            release.audio,
            edition: release.edition,
          ),
        );
        if (found != null) {
          final existingFile = candidate.copyWith(
            state: TaskState.completed,
            outputPath: found.uri,
            totalSegments: 1,
            completedSegments: 1,
            failedSegments: 0,
            queueSequence: ++_nextSequence,
            clearError: true,
            // The file was published by another task (or an older build).
            // Mark the reference as borrowed so deleting this task cannot
            // delete the shared file (2026-12-01 owner-safety fix).
            borrowedOutput: true,
            updatedAt: _clock(),
          );
          _tasks[existingFile.taskId] = existingFile;
          return EnqueueOutcome(
            task: existingFile,
            status: EnqueueStatus.alreadyPresent,
            message: 'already in Downloads',
          );
        }
      } catch (_) {
        // A MediaStore probe failure must not block a legitimate download.
      }
    }

    final now = _clock();
    final task = candidate.copyWith(
      queueSequence: ++_nextSequence,
      updatedAt: now,
    );
    _tasks[task.taskId] = task;
    _runtime[task.taskId] = _Runtime(settings: settings)..paused = _queuePaused;
    return EnqueueOutcome(
      task: task,
      status: EnqueueStatus.queued,
      message: _queuePaused ? 'downloads are paused' : null,
    );
  }

  @override
  Future<void> pause(String taskId) async {
    final changed = await _pauseTasks([taskId]);
    if (!changed) return;
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<void> resume(String taskId) async {
    if (_disposed) return;
    final changed = _resumeTasks([taskId], allowFailed: true);
    if (!changed && !_queuePaused) return;
    // An explicit resume releases a queue-wide hold: the user asked for work.
    _queuePaused = false;
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<void> pauseAll() async {
    _queuePaused = true;
    final changed = await _pauseTasks(_tasks.keys);
    await _persist();
    if (changed) _emit();
    schedule();
  }

  @override
  Future<void> resumeAll() async {
    final ids = _tasks.values
        .where((task) => task.state == TaskState.paused)
        .map((task) => task.taskId);
    final changed = _resumeTasks(ids, allowFailed: false);
    _queuePaused = false;
    await _persist();
    if (changed) _emit();
    schedule();
    // Releasing the queue hold re-arms persisted retries that came due
    // while paused (swarm C1-08).
    for (final task in _tasks.values) {
      if (task.state == TaskState.failed) _schedulePersistedRetry(task);
    }
  }

  @override
  Future<void> retryFailed() async {
    final ids = _tasks.values
        .where((task) => task.state == TaskState.failed)
        .map((task) => task.taskId);
    final changed = _retryTasks(ids);
    if (!changed) return;
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<void> pauseMany(Iterable<String> taskIds) async {
    final changed = await _pauseTasks(taskIds);
    if (!changed) return;
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<void> resumeMany(Iterable<String> taskIds) async {
    final changed = _resumeTasks(taskIds, allowFailed: false);
    if (!changed) return;
    _queuePaused = false;
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<void> retryMany(Iterable<String> taskIds) async {
    final changed = _retryTasks(taskIds);
    if (!changed) return;
    // Retry is recovery, not an explicit resume: a queue-wide pause stays in
    // force. Tasks are re-queued paused by _retryTasks while held.
    await _persist();
    _emit();
    schedule();
  }

  /// Pauses a set of tasks with ONE persistence/emission pass. Returns whether
  /// any task changed. A paused task keeps its runtime (paused) so resume can
  /// reuse it; a task without one gets it on resume.
  Future<bool> _pauseTasks(Iterable<String> taskIds) async {
    var changed = false;
    for (final taskId in taskIds.toSet()) {
      final task = _tasks[taskId];
      if (task == null || task.isTerminal) continue;
      final runtime = _runtime[taskId];
      if (task.state == TaskState.paused) {
        if (runtime != null) runtime.paused = true;
        continue;
      }
      if (runtime != null) {
        runtime.paused = true;
        runtime.cancel.cancel();
        // Fence the in-flight run immediately: a quick pause/resume must not
        // let the old run keep mutating state with a cancelled token (it was
        // the source of spurious "Download cancelled" failures). The old run
        // stays counted as active until _endRun so admission cannot overshoot.
        runtime.generation++;
        // Clear shared resolution so a resume cannot await a dead future (D-10).
        runtime.resolved = null;
        runtime.resolving = null;
      }
      _tasks[taskId] = task.copyWith(
        state: TaskState.paused,
        updatedAt: _clock(),
      );
      changed = true;
    }
    return changed;
  }

  /// Re-queues paused tasks (and failed tasks when [allowFailed]). One pass,
  /// no persistence. A live run still owns a runnable task, so the guard from
  /// P6.5 ARCH-10 stays.
  bool _resumeTasks(Iterable<String> taskIds, {required bool allowFailed}) {
    var changed = false;
    for (final taskId in taskIds.toSet()) {
      final task = _tasks[taskId];
      if (task == null) continue;
      if (task.state == TaskState.completed ||
          task.state == TaskState.cancelled) {
        continue;
      }
      final isFailed = task.state == TaskState.failed;
      if (isFailed && !allowFailed) continue;
      if (!isFailed && task.state != TaskState.paused) continue;
      final runtime = _runtime.putIfAbsent(
        taskId,
        () => _Runtime(settings: _settings()),
      );
      if (runtime.running && task.isRunnable) continue;
      runtime.paused = false;
      runtime.cancelled = false;
      runtime.resolved = null;
      runtime.resolving = null;
      // Fence any prefetch captured under the old generation (C1-07).
      runtime.generation++;
      // Manual resume/retry resets the auto-retry counter (fresh user intent).
      _tasks[taskId] = task.copyWith(
        state: TaskState.queued,
        clearError: true,
        clearRetryAfter: true,
        resetAutoRetries: true,
        updatedAt: _clock(),
      );
      changed = true;
    }
    return changed;
  }

  /// Re-queues failed tasks with a fresh auto-retry budget. One pass.
  bool _retryTasks(Iterable<String> taskIds) {
    var changed = false;
    for (final taskId in taskIds.toSet()) {
      final task = _tasks[taskId];
      if (task == null || task.state != TaskState.failed) continue;
      final runtime = _runtime.putIfAbsent(
        taskId,
        () => _Runtime(settings: _settings()),
      );
      // A retry while the queue is held re-queues as paused: it must not
      // release the global hold or start work behind the user's back.
      runtime.paused = _queuePaused;
      runtime.cancelled = false;
      runtime.resolved = null;
      runtime.resolving = null;
      runtime.generation++;
      _tasks[taskId] = task.copyWith(
        state: _queuePaused ? TaskState.paused : TaskState.queued,
        clearError: true,
        clearRetryAfter: true,
        resetAutoRetries: true,
        updatedAt: _clock(),
      );
      changed = true;
    }
    return changed;
  }

  @override
  Future<void> cancel(String taskId) => _remove(taskId, deleteOutput: false);

  @override
  Future<void> delete(String taskId) => _remove(taskId, deleteOutput: true);

  Future<void> _remove(String taskId, {required bool deleteOutput}) async {
    final task = _tasks[taskId];
    if (task == null) return;
    if (task.state == TaskState.completed && !deleteOutput) return;

    // Fence the run synchronously before any await (INV-S12, audit N2).
    final runtime = _runtime.remove(taskId);
    if (runtime != null) {
      runtime.cancelled = true;
      runtime.cancel.cancel();
      runtime.resolved = null;
      runtime.resolving = null;
    }
    _tasks.remove(taskId);

    // Persist the removal FIRST (swarm C1-12): a process kill during the
    // destructive cleanup below must not resurrect a deleted task from the
    // old registry row. Orphaned output/store artifacts left by a kill are
    // reclaimed by the restore-time sweep (C1-20).
    await _persist();
    _emit();

    if (deleteOutput) {
      final output = task.outputPath;
      // A borrowed output points at a file published by another task, on both
      // MediaStore (content:) and legacy (file:) storage. Never delete it.
      if (output != null && !task.borrowedOutput) {
        if (output.scheme == 'content') {
          await _deletePublished(output, owner: task.taskId);
        } else {
          try {
            final file = File(output.toFilePath());
            if (await file.exists()) await file.delete();
            final sidecar = File('${file.path}.owner');
            if (await sidecar.exists()) await sidecar.delete();
          } on FileSystemException {
            // The file may already be gone; forgetting the task still wins.
          } on UnsupportedError {
            // Corrupt path; nothing to delete.
          }
        }
      }
    }

    final store = _stores.remove(taskId);
    if (store != null) {
      await store.deleteTask();
    } else {
      await SegmentStore(root: _tasksRoot, taskId: taskId).deleteTask();
    }
    schedule();
  }

  @override
  Future<void> restore() async {
    final registryState = await _registry.loadState();
    _queuePaused = registryState.queuePaused;
    final loaded = registryState.tasks;
    if (loaded.isEmpty) {
      await _sweepOrphanStores();
      return;
    }

    // Consolidate duplicate legacy tasks by content key (D-13, decision D2):
    // prefer completed, then the most recently updated. A second pass by
    // library identity collapses rotated-session duplicates the same way
    // enqueue does (swarm C1-02): completed wins over a stale failed copy.
    final canonical = <String, DownloadTask>{};
    for (final task in loaded) {
      final key = task.dedupeKey;
      final existing = canonical[key];
      if (existing == null) {
        canonical[key] = task;
        continue;
      }
      canonical[key] = _preferCanonical(existing, task);
    }
    final byLibrary = <String, DownloadTask>{};
    for (final task in canonical.values) {
      final key = _libraryKey(
        task.animeTitle,
        task.episodeNumber,
        task.audio,
        task.edition,
      );
      final existing = byLibrary[key];
      byLibrary[key] = existing == null
          ? task
          : _preferCanonical(existing, task);
    }

    final merged = byLibrary.values.toList();
    // Legacy rows have no sequence: order by createdAt then task ID and
    // assign sequences after the highest known one (INV-S4, INV-S15).
    final ordered = [...merged]
      ..sort((a, b) {
        final sa = a.queueSequence ?? 1 << 62;
        final sb = b.queueSequence ?? 1 << 62;
        if (sa != sb) return sa.compareTo(sb);
        final created = a.createdAt.compareTo(b.createdAt);
        if (created != 0) return created;
        return a.taskId.compareTo(b.taskId);
      });
    var nextSeq = merged
        .map((task) => task.queueSequence ?? 0)
        .fold(0, (a, b) => a > b ? a : b);

    for (var task in ordered) {
      if (task.queueSequence == null) {
        task = task.copyWith(queueSequence: ++nextSeq);
      }
      // Mid-flight work cannot resume itself after a process death (FR-5.8).
      // A queued task stays queued and is admitted again (INV-S2) — unless
      // the user paused the whole queue, in which case it must stay paused.
      if (task.state == TaskState.resolving ||
          task.state == TaskState.downloading ||
          task.state == TaskState.assembling ||
          (_queuePaused && task.state == TaskState.queued)) {
        task = task.copyWith(state: TaskState.paused);
      }
      // Never trust a completed persisted state (INV-S11, D-13).
      if (task.state == TaskState.completed) {
        final output = task.outputPath;
        if (output == null) {
          task = task.copyWith(
            state: TaskState.failed,
            lastError: 'No output recorded',
            updatedAt: _clock(),
          );
        } else if (output.scheme == 'content') {
          // content:// outputs were previously trusted blindly (swarm
          // C1-11): verify the published entry still resolves to this URI.
          if (!await _contentOutputExists(task)) {
            task = task.copyWith(
              state: TaskState.failed,
              lastError: 'Downloaded file is missing',
              updatedAt: _clock(),
            );
          }
        } else {
          try {
            final file = File(output.toFilePath());
            if (!await file.exists() || await file.length() <= 0) {
              task = task.copyWith(
                state: TaskState.failed,
                lastError: 'Downloaded file is missing',
                updatedAt: _clock(),
              );
            }
          } on UnsupportedError {
            task = task.copyWith(
              state: TaskState.failed,
              lastError: 'Invalid output path',
              updatedAt: _clock(),
            );
          }
        }
      }
      _tasks[task.taskId] = task;
      if (task.isResumable && task.state != TaskState.paused) {
        _runtime[task.taskId] = _Runtime(settings: _settings());
      } else if (task.state == TaskState.paused) {
        _runtime[task.taskId] = _Runtime(settings: _settings())..paused = true;
      }
    }
    nextSequenceFromTasks();
    await _sweepOrphanStores();
    _lastOutputValidation = _clock();
    await _persist();
    _emit();
    schedule();
    // Re-arm persisted auto-retries lost to a process kill (swarm C1-08).
    for (final task in _tasks.values) {
      if (task.state == TaskState.failed) _schedulePersistedRetry(task);
    }
  }

  /// Deletes segment-store directories that no restored/current task owns
  /// (swarm C1-20): canonical-loser duplicates, tasks deleted before a kill
  /// interrupted cleanup, and other orphans must not leak disk forever.
  Future<void> _sweepOrphanStores() async {
    try {
      if (!await _tasksRoot.exists()) return;
      await for (final entity in _tasksRoot.list()) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        if (!_tasks.containsKey(name)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {
            // A locked/racing directory is retried on the next restore.
          }
        }
      }
    } catch (_) {
      // Sweep is best-effort; restore must not fail because of it.
    }
  }

  /// Verifies a MediaStore (content://) output still resolves to the task's
  /// recorded URI (swarm C1-11). Probes both the editioned and legacy
  /// filenames. Returns true when unverifiable (no probe configured or the
  /// probe itself fails) so a transient lookup error never flips a good
  /// download to failed.
  Future<bool> _contentOutputExists(DownloadTask task) async {
    final find = _findPublished;
    final output = task.outputPath;
    if (find == null || output == null) return true;
    final names = <String>{
      _episodeFileName(task.episodeNumber, task.audio, edition: task.edition),
      _episodeFileName(task.episodeNumber, task.audio),
    };
    for (final name in names) {
      try {
        final found = await find(
          folder: _sanitize(task.animeTitle),
          displayName: name,
        );
        if (found != null && found.uri.toString() == output.toString()) {
          return true;
        }
      } catch (_) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<int> validateOutputs({bool force = false}) async {
    // Startup double-check guard (P6.5 PERF-10): restore() already validated
    // every completed output moments ago; the Downloads tab's automatic
    // validation skips within the window. Pull-to-refresh passes force.
    final last = _lastOutputValidation;
    if (!force &&
        last != null &&
        _clock().difference(last) < const Duration(minutes: 1)) {
      return 0;
    }
    var changed = 0;
    final tasks = _tasks.values.toList();
    for (final task in tasks) {
      if (task.state != TaskState.completed) continue;
      final output = task.outputPath;
      if (output == null) continue;
      var missing = false;
      if (output.scheme == 'content') {
        missing = !await _contentOutputExists(task);
      } else {
        try {
          final file = File(output.toFilePath());
          missing = !await file.exists() || await file.length() <= 0;
        } on UnsupportedError {
          // Corrupt path; treat as missing below.
          missing = true;
        }
      }
      if (!missing) continue;
      // Re-read before writing (swarm C1-13): the task may have been
      // deleted or changed while the stat pass awaited.
      final current = _tasks[task.taskId];
      if (current == null ||
          current.state != TaskState.completed ||
          current.outputPath != output) {
        continue;
      }
      _tasks[task.taskId] = current.copyWith(
        state: TaskState.failed,
        lastError: 'File deleted outside app',
        updatedAt: _clock(),
      );
      changed++;
    }
    if (changed > 0) {
      await _persist();
      _emit();
    }
    _lastOutputValidation = _clock();
    return changed;
  }

  DateTime? _lastOutputValidation;

  DownloadTask _preferCanonical(DownloadTask a, DownloadTask b) {
    if (a.state == TaskState.completed && b.state != TaskState.completed) {
      return a;
    }
    if (b.state == TaskState.completed && a.state != TaskState.completed) {
      return b;
    }
    return a.updatedAt.isAfter(b.updatedAt) ? a : b;
  }

  void nextSequenceFromTasks() {
    final maxSeq = _tasks.values
        .map((task) => task.queueSequence ?? 0)
        .fold(0, (a, b) => a > b ? a : b);
    if (maxSeq > _nextSequence) _nextSequence = maxSeq;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final runtime in _runtime.values) {
      runtime.cancelled = true;
      runtime.cancel.cancel();
    }
    await Future.wait(_prefetches.map((run) => run.catchError((Object _) {})));
    _prefetches.clear();
    // Active runs must quiesce before dispose returns (swarm C1-14): a
    // successor repository on the same roots must never overlap a still-
    // writing predecessor on the same segment store.
    if (_runs.isNotEmpty) {
      await Future.wait(_runs.map((run) => run.catchError((Object _) {})));
      _runs.clear();
    }
    // Non-destructive (P6.5 PERF-01): dispose runs on provider rebuilds, not
    // only process teardown, so segment stores stay on disk. Restore
    // reconciles them on the next repository; cancel/delete remove their own
    // stores explicitly.
    _stores.clear();
    await _registry.drain();
    await _controller.close();
  }

  // ---- scheduler -----------------------------------------------------------

  /// Coalesced admission (handoff section 5.3). Every lifecycle transition
  /// calls this; it is safe to call re-entrantly (D-01).
  void schedule() {
    if (_disposed) return;
    if (_scheduling) {
      _scheduleAgain = true;
      return;
    }
    _scheduling = true;
    scheduleMicrotask(() async {
      try {
        do {
          _scheduleAgain = false;
          await _admitRunnable();
        } while (_scheduleAgain);
      } finally {
        _scheduling = false;
      }
    });
  }

  Future<void> _admitRunnable() async {
    if (_disposed || _queuePaused) return;
    final settings = _settings();
    final runnable =
        _tasks.values.where((task) => task.state == TaskState.queued).toList()
          ..sort((a, b) {
            final seq = (a.queueSequence ?? 1 << 62).compareTo(
              b.queueSequence ?? 1 << 62,
            );
            if (seq != 0) return seq;
            final created = a.createdAt.compareTo(b.createdAt);
            if (created != 0) return created;
            return a.taskId.compareTo(b.taskId);
          });
    for (final task in runnable) {
      if (_activeRuns >= settings.maxParallel) break;
      final runtime = _runtime[task.taskId];
      if (runtime == null || runtime.running || runtime.paused) continue;
      final token = runtime.beginRun(task.taskId);
      // Persisted diagnostics (P6.5 ARCH-14): runGeneration was parsed and
      // stored but never written; record it on admission.
      _tasks[task.taskId] = task.copyWith(runGeneration: runtime.generation);
      final run = _runTask(token);
      _runs.add(run);
      unawaited(
        run.whenComplete(() {
          _runs.remove(run);
        }),
      );
    }
    _prefetchResolutions(runnable, settings.resolveAhead);
  }

  /// Admission count includes runs that are still unwinding after a pause
  /// (INV-S3, audit N12).
  int get _activeRuns => _runtime.values.where((r) => r.running).length;

  /// Resolver ahead of the downloaders, bounded by `resolveAhead` (FR-5.2).
  void _prefetchResolutions(List<DownloadTask> queued, int resolveAhead) {
    for (final task in queued.take(resolveAhead)) {
      final runtime = _runtime[task.taskId];
      if (runtime == null || runtime.paused || runtime.cancelled) continue;
      if (runtime.running) continue;
      if (runtime.resolved != null || runtime.resolving != null) continue;
      final future = _resolve(task, runtime.cancel);
      runtime.resolving = future;
      // Generation-tagged (swarm C1-07): a resolver completing after a
      // pause/reactivate must not install its now-stale stream, and the
      // completion handler must never clear a newer future.
      final generation = runtime.generation;
      late final Future<void> tracked;
      tracked = future
          .then((stream) {
            if (runtime.generation == generation &&
                !runtime.paused &&
                !runtime.cancelled) {
              runtime.resolved = stream;
            }
          })
          .whenComplete(() {
            if (identical(runtime.resolving, future)) {
              runtime.resolving = null;
            }
            _prefetches.remove(tracked);
          })
          .catchError((Object _) {
            // The task's own run surfaces the failure with a proper state.
            // A failed prefetch is retried on the next admission, not here.
          });
      _prefetches.add(tracked);
    }
  }

  // ---- run -----------------------------------------------------------------

  bool _isCurrent(RunToken token) {
    final runtime = _runtime[token.taskId];
    final result = runtime != null && runtime.generation == token.generation;
    return result;
  }

  bool _isStopped(RunToken token) {
    final runtime = _runtime[token.taskId];
    if (runtime == null) return true;
    return runtime.paused || runtime.cancelled;
  }

  Future<StreamInfo> _ensureResolution(RunToken token) {
    final runtime = _runtime[token.taskId];
    final task = _tasks[token.taskId];
    if (runtime == null || task == null) {
      return Future.error(const StorageException('Task is gone'));
    }
    final resolved = runtime.resolved;
    if (resolved != null && !resolved.isExpired) return Future.value(resolved);
    final resolving = runtime.resolving;
    if (resolving != null) return resolving;
    final future = _resolve(task, token.cancel);
    runtime.resolving = future;
    return future
        .then((stream) {
          if (_isCurrent(token)) runtime.resolved = stream;
          return stream;
        })
        .whenComplete(() {
          if (identical(runtime.resolving, future)) {
            runtime.resolving = null;
          }
        });
  }

  Future<StreamInfo> _resolve(DownloadTask task, CancelToken cancel) {
    return _animePahe.resolveStream(
      AnimeRelease(
        number: task.episodeNumber,
        sessionId: task.episodeSessionId,
        animeSessionId: task.animeSessionId,
        audio: task.audio,
        playUrl: task.playUrl,
      ),
      quality: qualityFromLabel(task.qualityLabel),
      cancel: cancel,
    );
  }

  Future<void> _runTask(RunToken token) async {
    final taskId = token.taskId;
    try {
      if (!_isCurrent(token) || _isStopped(token)) return;
      var task = _tasks[taskId];
      if (task == null) return;

      _setState(task, TaskState.resolving);
      final stream = await _ensureResolution(token);
      if (!_isCurrent(token) || _isStopped(token)) return;

      task = _tasks[taskId];
      if (task == null) return;
      _setState(task, TaskState.downloading);

      final plan = await _engine.resolvePlan(
        stream,
        qualityLabel: task.qualityLabel,
        cancel: token.cancel,
      );
      if (!_isCurrent(token) || _isStopped(token)) return;

      final store = _stores.putIfAbsent(
        taskId,
        () => SegmentStore(root: _tasksRoot, taskId: taskId),
      );
      final manifest = await _manifestFor(task, plan, store);
      if (!_isCurrent(token) || _isStopped(token)) return;

      task = _tasks[taskId];
      if (task == null) return;
      _setState(
        task.copyWith(
          totalSegments: plan.segmentCount,
          completedSegments: manifest.completedSegments,
          failedSegments: manifest.failedSegments,
          playlistHash: manifest.playlistHash,
        ),
        TaskState.downloading,
      );

      await _downloadSegments(
        token: token,
        store: store,
        manifest: manifest,
        plan: plan,
        stream: stream,
      );
      if (!_isCurrent(token) || _isStopped(token)) return;

      task = _tasks[taskId];
      if (task == null) return;
      _setState(task, TaskState.assembling);
      final output = await _assemble(token, task, store, manifest);
      if (!_isCurrent(token) || _isStopped(token)) return;
      if (output == null) return;

      final completed = task.copyWith(
        state: TaskState.completed,
        outputPath: output,
        // Own published output from here on (swarm C1-21): a retry that
        // publishes its own file must not stay flagged borrowed.
        borrowedOutput: false,
        completedSegments: manifest.totalSegments,
        failedSegments: 0,
        clearError: true,
        clearRetryAfter: true,
        resetAutoRetries: true,
        updatedAt: _clock(),
      );
      _tasks[taskId] = completed;
      final runtime = _runtime[taskId];
      if (runtime != null && runtime.generation == token.generation) {
        _runtime.remove(taskId);
      }
      // Persist completion BEFORE temp cleanup (swarm C1-19): a cleanup or
      // persist failure must never rewrite a valid, published download as
      // failed. Both are best-effort from here; the in-memory completed
      // state is authoritative for this session and the next successful
      // persist writes the full snapshot.
      try {
        await _persist();
      } catch (error) {
        debugPrint('Download $taskId completion persist failed: $error');
      }
      if (!(runtime?.settings.keepTemp ?? false)) {
        final store = _stores.remove(taskId);
        if (store != null) {
          try {
            await store.deleteTask();
          } catch (_) {
            // Temp cleanup is best-effort; the restore sweep reclaims it.
          }
        }
      }
      _emit();
    } on ChallengeRequiredException catch (error) {
      await _failIfCurrent(token, error);
    } on AppException catch (error) {
      // A user pause/cancel is a controlled stop, never a failure (D-03).
      if (_isStopped(token) || !_isCurrent(token)) return;
      await _failIfCurrent(token, error);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        if (_isStopped(token) || !_isCurrent(token)) return;
        await _failIfCurrent(
          token,
          NetworkException('Download cancelled', cause: error),
        );
        return;
      }
      if (_isStopped(token) || !_isCurrent(token)) return;
      await _failIfCurrent(
        token,
        NetworkException('Network failure', cause: error),
      );
    } catch (error, stackTrace) {
      if (_isStopped(token) || !_isCurrent(token)) return;
      // Surface the failing class in the task error and keep a debug log
      // (P6.5 ARCH-09): a bare `StorageException('Download failed')` hid the
      // real cause from both the UI and diagnostics.
      debugPrint(
        'Download ${token.taskId} failed: '
        '${error.runtimeType}: $error\n$stackTrace',
      );
      await _failIfCurrent(
        token,
        StorageException(
          'Download failed (${error.runtimeType})',
          cause: error,
        ),
      );
    } finally {
      _endRun(token);
    }
  }

  /// Reuses the segment store only when the playlist fingerprint matches
  /// (INV-S10, D-09). Any drift resets the store. A legacy manifest without a
  /// fingerprint keeps its segments when the count still matches (migration,
  /// handoff section 5.8).
  Future<SegmentManifest> _manifestFor(
    DownloadTask task,
    HlsPlan plan,
    SegmentStore store,
  ) async {
    final fingerprint = plan.fingerprint;
    SegmentManifest? existing;
    if (await store.manifestFile.exists()) {
      try {
        existing = await store.readManifest();
      } on StorageException {
        existing = null;
      }
    }
    if (existing != null && existing.playlistHash == fingerprint) {
      return existing;
    }
    if (existing != null &&
        existing.playlistHash == null &&
        existing.totalSegments == plan.segmentCount) {
      // Stamp the legacy manifest with the current fingerprint on first
      // verified reuse (swarm C1-23) so the unverified same-count path can
      // only ever be taken once, not on every resume.
      final stamped = SegmentManifest(
        taskId: existing.taskId,
        episodeNumber: existing.episodeNumber,
        episodeSessionId: existing.episodeSessionId,
        audio: existing.audio,
        qualityLabel: existing.qualityLabel,
        totalSegments: existing.totalSegments,
        updatedAt: existing.updatedAt,
        playlistHash: fingerprint,
        segments: Map<int, SegmentRecord>.of(existing.segments),
      );
      await store.writeManifest(stamped);
      return stamped;
    }
    if (existing != null) {
      await store.reset();
    }
    return store.initialize(
      totalSegments: plan.segmentCount,
      episodeNumber: task.episodeNumber,
      episodeSessionId: task.episodeSessionId,
      audio: task.audio,
      qualityLabel: task.qualityLabel,
      playlistHash: fingerprint,
    );
  }

  Future<void> _downloadSegments({
    required RunToken token,
    required SegmentStore store,
    required SegmentManifest manifest,
    required HlsPlan plan,
    required StreamInfo stream,
  }) async {
    final pending = await store.missingOrCorrupt(manifest);
    var nextIndex = 0;
    var failure = false;
    // First root-cause segment error (swarm C1-09): preserved through the
    // failure throw so retry classification and the UI see the real class
    // (e.g. disk-full StorageException) instead of a generic network error.
    AppException? firstError;
    // Set on a fatal (challenge) error so siblings stop starting new
    // segments instead of fetching behind a terminal failure (C1-18).
    var fatal = false;
    // Coalesced manifest writes (P6.5 PERF-06): the serialized store chain
    // makes concurrent writes safe, but a full encode+fsync+rename per
    // segment is O(n²) per episode. A crash inside the window costs at most
    // one re-downloaded segment per worker; the final flush below covers the
    // tail before the completeness gate.
    var lastManifestWrite = DateTime.fromMillisecondsSinceEpoch(0);
    const manifestFlushInterval = Duration(milliseconds: 250);

    Future<void> worker() async {
      while (true) {
        if (fatal || !_isCurrent(token) || _isStopped(token)) return;
        final slot = nextIndex++;
        if (slot >= pending.length) return;
        final index = pending[slot];
        try {
          final bytes = await _downloadSegment(
            token,
            plan,
            index,
            stream.headers,
          );
          if (!_isCurrent(token) || _isStopped(token)) return;
          final record = await store.writeSegment(index, bytes);
          if (!_isCurrent(token)) return;
          manifest.segments[index] = record;
          final now = _clock();
          if (now.difference(lastManifestWrite) >= manifestFlushInterval) {
            lastManifestWrite = now;
            await store.writeManifest(manifest);
          }
          if (!_isCurrent(token)) return;
          _updateProgress(token, manifest);
        } on ChallengeRequiredException {
          fatal = true;
          rethrow;
        } on _RunStopped {
          // User pause/cancel exits the loop without a failed record (N11).
          return;
        } on AppException catch (error) {
          // User pause/cancel never writes a failed segment record (N11).
          if (_isStopped(token) || !_isCurrent(token)) return;
          manifest.segments[index] =
              (manifest.segments[index] ??
                      SegmentRecord(
                        index: index,
                        bytes: 0,
                        sha256: '',
                        state: SegmentState.failed,
                      ))
                  .copyWith(state: SegmentState.failed);
          lastManifestWrite = _clock();
          await store.writeManifest(manifest);
          if (!_isCurrent(token)) return;
          _updateProgress(token, manifest);
          failure = true;
          firstError ??= error;
        }
      }
    }

    final workers = List.generate(_settings().hlsWorkers, (_) => worker());
    await Future.wait(workers);
    await store.writeManifest(manifest);
    if (failure) {
      throw firstError ?? const NetworkException('One or more segments failed');
    }
    // Completeness gate without re-hashing (P6.5 PERF-03/ARCH-12): the write
    // path already recorded the checksum of the exact renamed bytes, so the
    // previous full-episode read+SHA-256 pass before assembly was redundant
    // work on the main isolate.
    final remaining = await store.incompleteIndices(manifest);
    if (remaining.isNotEmpty) {
      throw StorageException(
        '${remaining.length} segments missing after download',
      );
    }
  }

  Future<Uint8List> _downloadSegment(
    RunToken token,
    HlsPlan plan,
    int index,
    Map<String, String> headers,
  ) async {
    final settings = _settings();
    // One retry owner (decision D5, D-15). The HTTP layer performs a single
    // attempt for media bytes; only this loop retries, and only when allowed.
    final attempts = settings.autoRetry ? _segmentRetry.attempts : 1;
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      if (!_isCurrent(token) || _isStopped(token)) {
        throw _RunStopped();
      }
      try {
        return await _engine.fetchSegment(
          plan,
          index,
          headers: headers,
          cancel: token.cancel,
        );
      } on ChallengeRequiredException {
        rethrow;
      } on AppException catch (error) {
        lastError = error;
        if (!settings.autoRetry) rethrow;
        if (attempt < attempts) {
          await _cancellableDelay(
            token,
            _segmentRetry.delayForAttempt(attempt, _random),
          );
        }
      }
    }
    throw lastError is AppException
        ? lastError
        : const NetworkException('Segment failed');
  }

  Future<void> _cancellableDelay(RunToken token, Duration delay) async {
    final completer = Completer<void>();
    unawaited(
      _sleep(delay).then((_) {
        if (!completer.isCompleted) completer.complete();
      }),
    );
    unawaited(
      token.cancel.whenCancel.then((_) {
        if (!completer.isCompleted) completer.complete();
      }),
    );
    await completer.future;
  }

  void _updateProgress(RunToken token, SegmentManifest manifest) {
    if (!_isCurrent(token)) return;
    final task = _tasks[token.taskId];
    if (task == null) return;
    // Throttled to ~4 Hz per task (P6.5 PERF-07, D-16): the previous
    // per-segment emission re-sorted and rebroadcast the whole list at
    // segment-completion rate. State transitions emit immediately through
    // _setState, so the terminal state is never delayed.
    final now = _clock();
    final last = _lastProgressEmit[token.taskId];
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 250)) {
      return;
    }
    _lastProgressEmit[token.taskId] = now;
    _tasks[token.taskId] = task.copyWith(
      completedSegments: manifest.completedSegments,
      failedSegments: manifest.failedSegments,
      updatedAt: now,
    );
    _emit();
  }

  /// Assembles and publishes. Checks the run token before every durable
  /// action: a stale run may finish remuxing but must never write or publish
  /// output (INV-S12, D-11).
  Future<Uri?> _assemble(
    RunToken token,
    DownloadTask task,
    SegmentStore store,
    SegmentManifest manifest,
  ) async {
    if (!_isCurrent(token) || _isStopped(token)) return null;

    final animeDir = Directory(
      p.join(_libraryRoot.path, _sanitize(task.animeTitle)),
    );
    await animeDir.create(recursive: true);
    final name = _episodeFileName(
      task.episodeNumber,
      task.audio,
      edition: task.edition,
    );
    var target = File(p.join(animeDir.path, name));
    // Decision D7: never silently replace another task's output. An
    // existing file with NO recorded owner (legacy/manual, or a kill
    // between rename and sidecar in older builds) counts as a collision
    // too (swarm C1-17): suffix instead of overwriting unknown content.
    if (await target.exists()) {
      final owner = await _ownerOf(target);
      if (owner != task.taskId) {
        final stem = name.endsWith('.mp4')
            ? name.substring(0, name.length - 4)
            : name;
        target = File(
          p.join(
            animeDir.path,
            '$stem '
            '[${task.episodeSessionId.substring(0, min(6, task.episodeSessionId.length))}].mp4',
          ),
        );
      }
    }
    // File-based remux (swarm C1-06): segments are read and the MP4 is
    // written by the remux step itself; no whole-episode byte copies cross
    // isolate boundaries on this side.
    final temp = File('${target.path}.tmp');
    try {
      await _remux(store.segmentFiles(manifest.totalSegments), temp);
    } catch (_) {
      await temp.delete().catchError((Object _) => temp);
      rethrow;
    }
    if (!_isCurrent(token) || _isStopped(token)) {
      await temp.delete().catchError((Object _) => temp);
      return null;
    }
    if (!await temp.exists() || await temp.length() <= 0) {
      await temp.delete().catchError((Object _) => temp);
      throw const StorageException('Remux produced an empty MP4');
    }
    // Ownership sidecar BEFORE the rename (swarm C1-17): a kill between
    // rename and sidecar previously left an ownerless file that the next
    // task would overwrite. A sidecar without its file is harmless.
    try {
      await File(
        '${target.path}.owner',
      ).writeAsString(task.taskId, flush: true);
    } on FileSystemException {
      // Sidecar is best-effort; collision detection degrades gracefully.
    }
    await temp.rename(target.path);

    final length = await target.length();
    if (length <= 0) {
      throw const StorageException('Assembled MP4 is empty');
    }

    final publish = _publish;
    if (publish != null) {
      if (!_isCurrent(token) || _isStopped(token)) return null;
      final folder = _sanitize(task.animeTitle);
      final published = await publish(
        target,
        folder: folder,
        mimeType: 'video/mp4',
        owner: task.taskId,
      );
      if (!_isCurrent(token) || _isStopped(token)) {
        // A cancel/delete during publish must not leave a public copy the
        // task does not own. Best-effort rollback of the public copy and
        // the local staging file + sidecar (swarm C1-20).
        if (published != null) {
          await _deletePublished(published, owner: task.taskId);
        }
        await target.delete().catchError((Object _) => target);
        await File(
          '${target.path}.owner',
        ).delete().catchError((Object _) => target);
        return null;
      }
      if (published == null) {
        // Publish was configured but failed (swarm C1-10): fail honestly
        // with the segment store intact for retry, instead of completing
        // against a private staging file the user cannot find in Downloads.
        throw const StorageException('Could not publish episode to Downloads');
      }
      await _publishPoster(task, folder, animeDir);
      try {
        await target.delete();
      } on FileSystemException {
        // Staging copy is best-effort once the public copy exists.
      }
      return published;
    }
    return target.uri;
  }

  /// Sidecar used by decision D7 to detect output owned by another task.
  Future<String?> _ownerOf(File target) async {
    final meta = File('${target.path}.owner');
    if (!await meta.exists()) return null;
    try {
      return (await meta.readAsString()).trim();
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _publishPoster(
    DownloadTask task,
    String folder,
    Directory animeDir,
  ) async {
    final posterUrl = task.posterUrl;
    final fetch = _posterBytes;
    final publish = _publish;
    if (posterUrl == null || posterUrl.isEmpty || fetch == null) return;
    if (publish == null) return;

    final poster = File(p.join(animeDir.path, 'poster.jpg'));
    try {
      final bytes = await fetch(posterUrl);
      if (bytes == null || bytes.isEmpty) return;
      await poster.writeAsBytes(bytes, flush: true);
      await publish(poster, folder: folder, mimeType: 'image/jpeg');
    } on Exception {
      // The poster is cosmetic; an episode download must still succeed.
    }
    // Keep the staged poster beside the library copy. LocalPosterResolver
    // reads it so poster tiles never re-fetch an image already on the device
    // (2026-12-01). Cleanup is handled by task deletion, not here.
  }

  Future<void> _failIfCurrent(RunToken token, AppException error) async {
    if (!_isCurrent(token)) return;
    final task = _tasks[token.taskId];
    if (task == null) return;
    // Persist the retry deadline WITH the failure (swarm C1-08): previously
    // the pending retry lived only in an in-memory sleep closure, so a
    // process kill, dispose, or queue-pause during backoff silently lost it.
    final attempt = task.autoRetries;
    final retryDue =
        _isTransientRetry(error) &&
        _settings().autoRetry &&
        attempt < _maxAutoRetries;
    final due = retryDue
        ? _clock().add(Duration(seconds: 10 << attempt))
        : null;
    final next = task.copyWith(
      state: TaskState.failed,
      lastError: error.message,
      retryAfter: due,
      clearRetryAfter: !retryDue,
      updatedAt: _clock(),
    );
    _tasks[token.taskId] = next;
    await _persist();
    _emit();
    if (retryDue && due != null && !_queuePaused) {
      // Sleep the exact backoff now; the persisted deadline (due) is what
      // restore/resume re-arming uses, so an epsilon of clock drift between
      // the two computations cannot shorten the fresh-failure wait.
      _schedulePersistedRetry(next, delay: Duration(seconds: 10 << attempt));
    }
  }

  static bool _isTransientRetry(AppException error) =>
      error is NetworkException ||
      (error is ExtractionException && error is! AudioUnavailableException);

  /// Maximum automatic re-queue after a failure before the task stays
  /// Failed for the user (2026-11-03: season batches hit per-release
  /// transient failures; manual retries were the only recovery). A manual
  /// resume or re-enqueue resets the counter to 0.
  static const _maxAutoRetries = 3;

  /// Task-level auto-retry: after a TRANSIENT network or Kwik-unpack failure,
  /// re-queue the task after a growing delay (10s, 20s, 40s). The deadline is
  /// persisted on the task (`retryAfter`, swarm C1-08), so restore and
  /// resume-all re-arm it after a kill/pause. The timer only fires when the
  /// task is still failed with the same deadline — a manual resume,
  /// re-enqueue, cancel or delete clears/changes it, so nothing needs hard
  /// cancellation. Non-transient failures (challenge, parse, storage,
  /// requested audio unavailable) never get a deadline.
  void _schedulePersistedRetry(DownloadTask failed, {Duration? delay}) {
    final due = failed.retryAfter;
    if (due == null || _disposed) return;
    if (!_settings().autoRetry) return;
    if (failed.autoRetries >= _maxAutoRetries) return;
    // Ensure a runtime exists for the fire-time paused/cancelled checks
    // (restored failed tasks may not have one yet).
    _runtime.putIfAbsent(failed.taskId, () => _Runtime(settings: _settings()));
    final remaining = delay ?? due.difference(_clock());
    unawaited(() async {
      await _sleep(remaining.isNegative ? Duration.zero : remaining);
      await _firePersistedRetry(failed.taskId, due);
    }());
  }

  Future<void> _firePersistedRetry(String taskId, DateTime due) async {
    if (_disposed || _queuePaused) return;
    final task = _tasks[taskId];
    if (task == null || task.state != TaskState.failed) return;
    if (task.retryAfter != due) return;
    final runtime = _runtime[taskId];
    if (runtime == null || runtime.paused || runtime.cancelled) return;
    final requeued = task.copyWith(
      state: TaskState.queued,
      autoRetries: task.autoRetries + 1,
      clearError: true,
      clearRetryAfter: true,
      updatedAt: _clock(),
    );
    _tasks[taskId] = requeued;
    await _persist();
    _emit();
    schedule();
  }

  /// Clears admission state for this generation and refills (D-01). A stale
  /// run never clears a newer run's admission (INV-S12).
  void _endRun(RunToken token) {
    final runtime = _runtime[token.taskId];
    runtime?.endRun(token.generation);
    _lastProgressEmit.remove(token.taskId);
    schedule();
  }

  void _setState(DownloadTask task, TaskState state) {
    _tasks[task.taskId] = task.copyWith(state: state, updatedAt: _clock());
    _emit();
  }

  void _emit() {
    if (_disposed) return;
    _controller.add(tasks);
  }

  Future<void> _persist() => _registry.save(tasks, queuePaused: _queuePaused);

  String _newTaskId() {
    final random = _random.nextInt(1 << 32).toRadixString(16);
    return '${_clock().microsecondsSinceEpoch.toRadixString(16)}-$random';
  }

  DownloadTask _reactivateForRelease(
    DownloadTask task,
    Anime anime,
    AnimeRelease release, {
    required DownloadSettings settings,
  }) {
    final runtime = _runtime.putIfAbsent(
      task.taskId,
      () => _Runtime(settings: settings),
    );
    runtime.paused = _queuePaused;
    runtime.cancelled = false;
    runtime.resolved = null;
    runtime.resolving = null;
    // Fence prefetches/resolutions captured under the old release (C1-07)
    // and drop stale output state from the failed incarnation (C1-21).
    runtime.generation++;
    final reactivated = task.copyWith(
      animeSessionId: anime.sessionId,
      animeTitle: anime.title,
      posterUrl: anime.posterUrl,
      episodeSessionId: release.sessionId,
      edition: release.edition,
      clearEdition: release.edition == null || release.edition!.isEmpty,
      playUrl: release.playUrl,
      audio: release.audio,
      state: _queuePaused ? TaskState.paused : TaskState.queued,
      clearError: true,
      clearRetryAfter: true,
      clearOutputPath: true,
      borrowedOutput: false,
      resetAutoRetries: true,
      updatedAt: _clock(),
    );
    _tasks[task.taskId] = reactivated;
    return reactivated;
  }

  String _libraryKey(
    String title,
    int episodeNumber,
    AudioVariant audio,
    String? edition,
  ) => DownloadTask.buildLibraryKey(
    title,
    episodeNumber,
    audio,
    edition: edition,
  );

  /// Output filename. Edition participates when present (swarm C1-03):
  /// without it, a second edition of the same episode+audio published to
  /// the first edition's filename and the native layer returned the first
  /// edition's URI as the second task's output — a silent wrong-content
  /// completion.
  static String _episodeFileName(
    int number,
    AudioVariant audio, {
    String? edition,
  }) {
    final base =
        'E${number.toString().padLeft(3, '0')} - '
        '${audio.name.toUpperCase()}';
    if (edition == null || edition.trim().isEmpty) return '$base.mp4';
    final safeEdition = edition.replaceAll(RegExp(r'[^\w\s.-]'), '').trim();
    if (safeEdition.isEmpty) return '$base.mp4';
    return '$base ($safeEdition).mp4';
  }

  static String _sanitize(String title) => sanitizeForPath(title);
}

/// Internal control-flow signal: the run stopped because the user paused or
/// cancelled it. Never surfaces as a task failure (P6.5 ARCH-09 replaces the
/// `'Download paused'` string sentinel, which a rename could have silently
/// turned into failed-segment records).
class _RunStopped implements Exception {}

class _Runtime {
  _Runtime({required this.settings});

  DownloadSettings settings;
  int generation = 0;
  CancelToken cancel = CancelToken();
  bool paused = false;
  bool cancelled = false;
  StreamInfo? resolved;
  Future<StreamInfo>? resolving;

  /// Every admitted run that has not reached its [endRun] yet. A pause bumps
  /// [generation] to fence the in-flight run immediately, but keeps counting
  /// it as active until it actually unwinds so admission cannot overshoot
  /// maxParallel (INV-S3).
  final Set<int> _activeGenerations = {};

  bool get running => _activeGenerations.isNotEmpty;

  RunToken beginRun(String taskId) {
    generation++;
    cancel = CancelToken();
    _activeGenerations.add(generation);
    return RunToken(taskId: taskId, generation: generation, cancel: cancel);
  }

  void endRun(int runGeneration) {
    _activeGenerations.remove(runGeneration);
  }
}

/// Playlist fingerprint inputs (INV-S10, D-09). Excludes expiring query
/// tokens so a rotated CDN token does not invalidate a resume.
extension HlsPlanFingerprint on HlsPlan {
  String get fingerprint {
    final buffer = StringBuffer()
      ..write(mediaSequence)
      ..write('|')
      ..write(segmentCount)
      ..write('|')
      ..write(keyUri?.host ?? '')
      ..write(keyUri?.path ?? '')
      ..write('|');
    for (final segment in segments) {
      buffer
        ..write(segment.host)
        ..write(segment.path)
        ..write(',');
    }
    return sha256.convert(buffer.toString().codeUnits).toString();
  }
}
