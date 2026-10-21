import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:lm_video_download/lm_video_download.dart';
import 'package:path/path.dart' as p;

import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/stream_info.dart';
import '../../services/download_destination.dart';
import '../download/hls_engine.dart';
import '../http/pahe_http_client.dart';
import '../storage/segment_store.dart';
import '../storage/task_registry.dart';
import 'animepahe_repository.dart';

/// Contract from the specification (Appendix C), extended with task listing,
/// state streams and outcome-aware enqueue the downloads UI needs.
abstract class DownloadRepository {
  Future<EnqueueOutcome> enqueue(
    Anime anime,
    AnimeRelease release, {
    String? qualityLabel,
  });

  List<DownloadTask> get tasks;

  Stream<List<DownloadTask>> watchTasks();

  Stream<DownloadTask> watchTask(String taskId);

  Future<void> pause(String taskId);

  Future<void> resume(String taskId);

  Future<void> cancel(String taskId);

  /// Removes a task and, when it completed, its downloaded file.
  Future<void> delete(String taskId);

  /// Loads persisted tasks after a process restart. Tasks that were mid-flight
  /// are demoted to `paused` so the UI can offer resume (FR-5.8).
  Future<void> restore();

  /// Validates completed outputs against the filesystem. Tasks whose file was
  /// deleted outside the app are marked `failed`. Returns the number of tasks
  /// that changed state.
  Future<int> validateOutputs();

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
    });

/// Outcome of one [DownloadRepository.enqueue] call (decision D2, defect D-18).
enum EnqueueStatus {
  /// A new task was created and queued.
  queued,

  /// A non-terminal task for the same content already exists.
  alreadyPresent,

  /// A failed task was reset to queued and will download again.
  reactivated,
}

class EnqueueOutcome {
  const EnqueueOutcome({
    required this.task,
    required this.status,
    this.message,
  });

  final DownloadTask task;
  final EnqueueStatus status;

  /// Human-readable detail, e.g. `already downloaded at 1080p`.
  final String? message;
}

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
    Future<Uint8List> Function(Uint8List ts)? remux,
    PublishFile? publish,
    Future<Uint8List?> Function(String url)? posterBytes,
    Future<bool> Function(Uri uri)? deletePublished,
    Future<void> Function(Duration)? sleep,
    Random? random,
    DateTime Function()? clock,
  }) : _animePahe = animePahe,
       _engine = engine,
       _registry = registry,
       _tasksRoot = tasksRoot,
       _libraryRoot = libraryRoot,
       _settings = settings,
       _remux = remux ?? _remuxInIsolate,
       _publish = publish,
       _posterBytes = posterBytes,
       _deletePublished =
           deletePublished ?? const DownloadDestination().deletePublished,
       _sleep = sleep ?? Future<void>.delayed,
       _random = random ?? Random(),
       _clock = clock ?? DateTime.now;

  static Future<Uint8List> _remuxInIsolate(Uint8List ts) {
    return Isolate.run(() => remuxTsToMp4(ts));
  }

  final AnimePaheRepository _animePahe;
  final HlsEngine _engine;
  final TaskRegistry _registry;
  final Directory _tasksRoot;
  final Directory _libraryRoot;
  final DownloadSettingsProvider _settings;
  final Future<Uint8List> Function(Uint8List ts) _remux;
  final PublishFile? _publish;
  final Future<Uint8List?> Function(String url)? _posterBytes;
  final Future<bool> Function(Uri uri) _deletePublished;
  final Future<void> Function(Duration) _sleep;
  final Random _random;
  final DateTime Function() _clock;

  final Map<String, DownloadTask> _tasks = {};
  final Map<String, _Runtime> _runtime = {};
  final Map<String, SegmentStore> _stores = {};
  final Set<Future<void>> _prefetches = {};
  final _controller = StreamController<List<DownloadTask>>.broadcast();
  bool _disposed = false;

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
    controller.onListen = () {
      _controller.stream.listen((_) {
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
    return controller.stream;
  }

  // ---- public lifecycle ----------------------------------------------------

  @override
  Future<EnqueueOutcome> enqueue(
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
      state: TaskState.queued,
      createdAt: _clock(),
      updatedAt: _clock(),
    );
    final key = candidate.dedupeKey;

    // One task per content key (INV-S7, decision D1/D2). Cancelled tasks do
    // not own the key: re-enqueueing after a cancel creates a fresh task.
    final existing = _tasks.values
        .where((task) => task.dedupeKey == key && task.state != TaskState.cancelled)
        .toList();
    if (existing.isNotEmpty) {
      final task = existing.first;
      switch (task.state) {
        case TaskState.completed:
          return EnqueueOutcome(
            task: task,
            status: EnqueueStatus.alreadyPresent,
            message: 'already downloaded at ${task.qualityLabel}',
          );
        case TaskState.failed:
          final reactivated = task.copyWith(
            state: TaskState.queued,
            clearError: true,
            updatedAt: _clock(),
          );
          _tasks[task.taskId] = reactivated;
          _runtime[task.taskId] ??= _Runtime(settings: settings);
          await _persist();
          _emit();
          schedule();
          return EnqueueOutcome(
            task: reactivated,
            status: EnqueueStatus.reactivated,
          );
        case TaskState.queued:
        case TaskState.resolving:
        case TaskState.downloading:
        case TaskState.assembling:
        case TaskState.paused:
        case TaskState.cancelled:
          return EnqueueOutcome(
            task: task,
            status: EnqueueStatus.alreadyPresent,
          );
      }
    }

    final now = _clock();
    final task = candidate.copyWith(
      queueSequence: ++_nextSequence,
      updatedAt: now,
    );
    _tasks[task.taskId] = task;
    _runtime[task.taskId] = _Runtime(settings: settings);
    await _persist();
    _emit();
    schedule();
    return EnqueueOutcome(task: task, status: EnqueueStatus.queued);
  }

  @override
  Future<void> pause(String taskId) async {
    final task = _tasks[taskId];
    final runtime = _runtime[taskId];
    if (task == null || runtime == null) return;
    if (task.isTerminal) return;
    runtime.paused = true;
    runtime.cancel.cancel();
    // Clear shared resolution so a resume cannot await a dead future (D-10).
    runtime.resolved = null;
    runtime.resolving = null;
    _setState(task, TaskState.paused);
    await _persist();
    schedule();
  }

  @override
  Future<void> resume(String taskId) async {
    final task = _tasks[taskId];
    if (task == null || _disposed) return;
    if (task.state == TaskState.completed ||
        task.state == TaskState.cancelled) {
      return;
    }
    final runtime = _runtime.putIfAbsent(
      taskId,
      () => _Runtime(settings: _settings()),
    );
    // A live run owns the task; flipping its state mid-flight corrupts it.
    // But resume must still proceed — the scheduler waits for the old run
    // to exit before admitting a new one (handoff 5.4).
    if (runtime.running && task.state == TaskState.queued) return;
    runtime.paused = false;
    runtime.cancelled = false;
    runtime.resolved = null;
    runtime.resolving = null;
    _setState(task.copyWith(clearError: true), TaskState.queued);
    await _persist();
    schedule();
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

    if (deleteOutput) {
      final output = task.outputPath;
      if (output != null) {
        if (output.scheme == 'content') {
          await _deletePublished(output);
        } else {
          try {
            final file = File(output.toFilePath());
            if (await file.exists()) await file.delete();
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
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<void> restore() async {
    final loaded = await _registry.load();
    if (loaded.isEmpty) return;

    // Consolidate duplicate legacy tasks by content key (D-13, decision D2):
    // prefer completed, then the most recently updated.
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

    final merged = canonical.values.toList();
    // Legacy rows have no sequence: order by createdAt then task ID and
    // assign sequences after the highest known one (INV-S4, INV-S15).
    final ordered = [...merged]..sort((a, b) {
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
      // A queued task stays queued and is admitted again (INV-S2).
      if (task.state == TaskState.resolving ||
          task.state == TaskState.downloading ||
          task.state == TaskState.assembling) {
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
        } else if (output.scheme != 'content') {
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
    await _persist();
    _emit();
    schedule();
  }

  @override
  Future<int> validateOutputs() async {
    var changed = 0;
    final tasks = _tasks.values.toList();
    for (final task in tasks) {
      if (task.state != TaskState.completed) continue;
      final output = task.outputPath;
      if (output == null) continue;
      if (output.scheme == 'content') continue;
      try {
        final file = File(output.toFilePath());
        if (await file.exists() && await file.length() > 0) continue;
      } on UnsupportedError {
        // Corrupt path; treat as missing below.
      }
      _tasks[task.taskId] = task.copyWith(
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
    return changed;
  }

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
    // Skip stores for completed tasks with keepTemp (audit finding: dispose
    // deleted them, losing segment data on cross-restart resume).
    for (final entry in _stores.entries) {
      final task = _tasks[entry.key];
      if (task != null && task.state == TaskState.completed) continue;
      await entry.value.deleteTask();
    }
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
    if (_disposed) return;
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
      unawaited(_runTask(token));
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
      late final Future<void> tracked;
      tracked = future
          .then((stream) {
            if (!runtime.paused && !runtime.cancelled) {
              runtime.resolved = stream;
            }
          })
          .whenComplete(() {
            runtime.resolving = null;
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
      quality:
          int.tryParse(
            RegExp(r'\d+').firstMatch(task.qualityLabel)?.group(0) ?? '',
          ) ??
          1080,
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

      await _downloadSegments(token: token, store: store, manifest: manifest, plan: plan, stream: stream);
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
        completedSegments: manifest.totalSegments,
        failedSegments: 0,
        clearError: true,
        updatedAt: _clock(),
      );
      _tasks[taskId] = completed;
      final runtime = _runtime[taskId];
      if (runtime != null && runtime.generation == token.generation) {
        _runtime.remove(taskId);
      }
      if (!(runtime?.settings.keepTemp ?? false)) {
        final store = _stores.remove(taskId);
        if (store != null) {
          await store.deleteTask();
        }
      }
      await _persist();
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
    } catch (error) {
      if (_isStopped(token) || !_isCurrent(token)) return;
      await _failIfCurrent(
        token,
        StorageException('Download failed', cause: error),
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
      return existing;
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

    Future<void> worker() async {
      while (true) {
        if (!_isCurrent(token) || _isStopped(token)) return;
        final slot = nextIndex++;
        if (slot >= pending.length) return;
        final index = pending[slot];
        try {
          final bytes = await _downloadSegment(token, plan, index, stream.headers);
          if (!_isCurrent(token) || _isStopped(token)) return;
          final record = await store.writeSegment(index, bytes);
          if (!_isCurrent(token)) return;
          manifest.segments[index] = record;
          await store.writeManifest(manifest);
          if (!_isCurrent(token)) return;
          _updateProgress(token, manifest);
        } on ChallengeRequiredException {
          rethrow;
        } on AppException catch (error) {
          // User pause/cancel never writes a failed segment record (N11).
          if (_isStopped(token) || !_isCurrent(token)) return;
          if (error.message == 'Download paused') return;
          manifest.segments[index] =
              (manifest.segments[index] ??
                      SegmentRecord(
                        index: index,
                        bytes: 0,
                        sha256: '',
                        state: SegmentState.failed,
                      ))
                  .copyWith(state: SegmentState.failed);
          await store.writeManifest(manifest);
          if (!_isCurrent(token)) return;
          _updateProgress(token, manifest);
          failure = true;
        }
      }
    }

    final workers = List.generate(
      _settings().hlsWorkers,
      (_) => worker(),
    );
    await Future.wait(workers);
    if (failure) {
      throw const NetworkException('One or more segments failed');
    }
    final remaining = await store.missingOrCorrupt(manifest);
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
        throw const NetworkException('Download paused');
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
    _tasks[token.taskId] = task.copyWith(
      completedSegments: manifest.completedSegments,
      failedSegments: manifest.failedSegments,
      updatedAt: _clock(),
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
    final ts = await store.readAllSegments(manifest.totalSegments);
    // Pass bytes directly; BytesBuilder.takeBytes() already returns
    // Uint8List. The previous Uint8List.fromList copy doubled peak memory
    // (audit D-17).
    final mp4 = await _remux(ts);
    if (mp4.isEmpty) {
      throw const StorageException('Remux produced an empty MP4');
    }
    if (!_isCurrent(token) || _isStopped(token)) return null;

    final animeDir = Directory(
      p.join(_libraryRoot.path, _sanitize(task.animeTitle)),
    );
    await animeDir.create(recursive: true);
    final name =
        'E${task.episodeNumber.toString().padLeft(3, '0')} - '
        '${task.audio.name.toUpperCase()}.mp4';
    var target = File(p.join(animeDir.path, name));
    // Decision D7: never silently replace another task's output.
    if (await target.exists()) {
      final owner = await _ownerOf(target);
      if (owner != null && owner != task.taskId) {
        target = File(
          p.join(
            animeDir.path,
            'E${task.episodeNumber.toString().padLeft(3, '0')} - '
                '${task.audio.name.toUpperCase()} '
                '[${task.episodeSessionId.substring(0, min(6, task.episodeSessionId.length))}].mp4',
          ),
        );
      }
    }
    final temp = File('${target.path}.tmp');
    final handle = await temp.open(mode: FileMode.write);
    try {
      await handle.writeFrom(mp4);
      await handle.flush();
    } finally {
      await handle.close();
    }
    if (!_isCurrent(token) || _isStopped(token)) {
      await temp.delete().catchError((Object _) => temp);
      return null;
    }
    await temp.rename(target.path);
    // Write ownership sidecar for collision detection (decision D7).
    try {
      await File('${target.path}.owner').writeAsString(task.taskId, flush: true);
    } on FileSystemException {
      // Sidecar is best-effort; collision detection degrades gracefully.
    }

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
      );
      if (!_isCurrent(token) || _isStopped(token)) {
        // A cancel/delete during publish must not leave a public copy the
        // task does not own. Best-effort rollback.
        if (published != null) {
          await _deletePublished(published);
        }
        return null;
      }
      if (published != null) {
        await _publishPoster(task, folder, animeDir);
        try {
          await target.delete();
        } on FileSystemException {
          // Staging copy is best-effort once the public copy exists.
        }
        return published;
      }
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
    } finally {
      try {
        if (await poster.exists()) await poster.delete();
      } on FileSystemException {
        // Best-effort cleanup of the staging poster.
      }
    }
  }

  Future<void> _failIfCurrent(RunToken token, AppException error) async {
    if (!_isCurrent(token)) return;
    final task = _tasks[token.taskId];
    if (task == null) return;
    final next = task.copyWith(
      state: TaskState.failed,
      lastError: error.message,
      updatedAt: _clock(),
    );
    _tasks[token.taskId] = next;
    await _persist();
    _emit();
  }

  /// Clears admission state for this generation and refills (D-01). A stale
  /// run never clears a newer run's admission (INV-S12).
  void _endRun(RunToken token) {
    final runtime = _runtime[token.taskId];
    if (runtime != null && runtime.generation == token.generation) {
      runtime.running = false;
    }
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

  Future<void> _persist() => _registry.save(tasks);

  String _newTaskId() {
    final random = _random.nextInt(1 << 32).toRadixString(16);
    return '${_clock().microsecondsSinceEpoch.toRadixString(16)}-$random';
  }

  static String _sanitize(String title) {
    final cleaned = title.replaceAll(RegExp(r'[^\w\s.-]'), '').trim();
    final collapsed = cleaned.replaceAll(RegExp(r'\s+'), ' ');
    return collapsed.isEmpty ? 'Unknown Anime' : collapsed;
  }
}

class _Runtime {
  _Runtime({required this.settings});

  DownloadSettings settings;
  int generation = 0;
  CancelToken cancel = CancelToken();
  bool running = false;
  bool paused = false;
  bool cancelled = false;
  StreamInfo? resolved;
  Future<StreamInfo>? resolving;

  RunToken beginRun(String taskId) {
    generation++;
    cancel = CancelToken();
    running = true;
    return RunToken(
      taskId: taskId,
      generation: generation,
      cancel: cancel,
    );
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
