import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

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

/// Contract from the specification (Appendix C), extended with task listing
/// and state streams the downloads UI needs.
abstract class DownloadRepository {
  Future<DownloadTask> enqueue(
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
  final Map<String, Future<void>> _running = {};
  final Set<Future<void>> _prefetches = {};
  final _controller = StreamController<List<DownloadTask>>.broadcast();
  bool _disposed = false;

  static final RetryPolicy _segmentRetry = RetryPolicy(
    attempts: 5,
    baseDelay: const Duration(seconds: 1),
    maxDelay: const Duration(seconds: 30),
    jitter: 0.2,
  );

  @override
  List<DownloadTask> get tasks {
    final list = _tasks.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  @override
  Stream<List<DownloadTask>> watchTasks() async* {
    yield tasks;
    yield* _controller.stream;
  }

  @override
  Stream<DownloadTask> watchTask(String taskId) async* {
    final current = _tasks[taskId];
    if (current != null) yield current;
    await for (final _ in _controller.stream) {
      final task = _tasks[taskId];
      if (task != null) yield task;
    }
  }

  @override
  Future<DownloadTask> enqueue(
    Anime anime,
    AnimeRelease release, {
    String? qualityLabel,
  }) async {
    final settings = _settings();
    final quality = qualityLabel ?? settings.qualityLabel;
    final existing = _tasks.values.where(
      (task) =>
          task.episodeSessionId == release.sessionId &&
          task.audio == release.audio &&
          task.qualityLabel == quality &&
          !task.isTerminal,
    );
    if (existing.isNotEmpty) return existing.first;

    final now = _clock();
    final task = DownloadTask(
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
      createdAt: now,
      updatedAt: now,
    );
    _tasks[task.taskId] = task;
    _runtime[task.taskId] = _Runtime(settings: settings);
    await _persist();
    _emit();
    _pump();
    return task;
  }

  @override
  Future<void> pause(String taskId) async {
    final task = _tasks[taskId];
    final runtime = _runtime[taskId];
    if (task == null || runtime == null) return;
    if (task.state == TaskState.completed ||
        task.state == TaskState.cancelled ||
        task.state == TaskState.failed) {
      return;
    }
    runtime.paused = true;
    runtime.cancel.cancel();
    _setState(task, TaskState.paused);
    await _persist();
  }

  @override
  Future<void> resume(String taskId) async {
    final task = _tasks[taskId];
    if (task == null || _disposed) return;
    if (task.state == TaskState.completed ||
        task.state == TaskState.cancelled) {
      return;
    }
    // Failed tasks lose their runtime in _fail; recreate it so retry works.
    final runtime = _runtime.putIfAbsent(
      taskId,
      () => _Runtime(settings: _settings()),
    );
    runtime.paused = false;
    runtime.cancelled = false;
    runtime.cancel = CancelToken();
    _setState(task.copyWith(clearError: true), TaskState.queued);
    await _persist();
    _pump();
  }

  @override
  Future<void> cancel(String taskId) async {
    final task = _tasks[taskId];
    if (task == null) return;
    if (task.state == TaskState.completed) return;
    final runtime = _runtime.remove(taskId);
    if (runtime != null) {
      runtime.cancelled = true;
      runtime.cancel.cancel();
    }
    _tasks.remove(taskId);
    await _store(taskId).deleteTask();
    await _persist();
    _emit();
    _pump();
  }

  @override
  Future<void> delete(String taskId) async {
    final task = _tasks[taskId];
    if (task == null) return;
    final runtime = _runtime.remove(taskId);
    if (runtime != null) {
      runtime.cancelled = true;
      runtime.cancel.cancel();
    }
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
        }
      }
    }
    _tasks.remove(taskId);
    await _store(taskId).deleteTask();
    await _persist();
    _emit();
    _pump();
  }

  @override
  Future<void> restore() async {
    final loaded = await _registry.load();
    for (final task in loaded) {
      final restored = task.isResumable
          ? task.copyWith(state: TaskState.paused)
          : task;
      _tasks[restored.taskId] = restored;
      if (restored.isResumable) {
        _runtime[restored.taskId] = _Runtime(settings: _settings());
      }
    }
    if (loaded.isNotEmpty) {
      await _persist();
      _emit();
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final runtime in _runtime.values) {
      runtime.cancelled = true;
      runtime.cancel.cancel();
    }
    // Let in-flight task runs and prefetches settle so no write lands after
    // dispose.
    await Future.wait([
      ..._running.values.map((run) => run.catchError((Object _) {})),
      ..._prefetches.map((run) => run.catchError((Object _) {})),
    ]);
    _running.clear();
    _prefetches.clear();
    await _controller.close();
  }

  // ---- orchestration -------------------------------------------------------

  int get _activeCount => _runtime.values
      .where((runtime) => runtime.running && !runtime.paused)
      .length;

  void _pump() {
    if (_disposed) return;
    final settings = _settings();
    final queued =
        _tasks.values.where((task) => task.state == TaskState.queued).toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (final task in queued) {
      if (_activeCount >= settings.maxParallel) break;
      final runtime = _runtime[task.taskId];
      if (runtime == null || runtime.running || runtime.paused) continue;
      runtime.running = true;
      final run = _runTask(task.taskId);
      late final Future<void> tracked;
      tracked = run.whenComplete(() {
        if (identical(_running[task.taskId], tracked)) {
          _running.remove(task.taskId);
        }
      });
      _running[task.taskId] = tracked;
    }
    _prefetchResolutions(queued, settings.resolveAhead);
  }

  /// Resolver ahead of the downloaders, bounded by `resolveAhead` (FR-5.2).
  /// Resolved streams are short-lived, so only the next few queued tasks are
  /// resolved early.
  void _prefetchResolutions(List<DownloadTask> queued, int resolveAhead) {
    for (final task in queued.take(resolveAhead)) {
      final runtime = _runtime[task.taskId];
      if (runtime == null || runtime.paused || runtime.cancelled) continue;
      if (runtime.resolved != null || runtime.resolving != null) continue;
      final future = _resolve(task, runtime);
      runtime.resolving = future;
      late final Future<void> tracked;
      tracked = future
          .then((stream) {
            runtime.resolved = stream;
          })
          .whenComplete(() {
            runtime.resolving = null;
            _prefetches.remove(tracked);
          })
          .catchError((Object _) {
            // The task's own run surfaces the failure with a proper state.
          });
      _prefetches.add(tracked);
    }
  }

  Future<StreamInfo> _ensureResolution(String taskId) {
    final runtime = _runtime[taskId];
    final task = _tasks[taskId];
    if (runtime == null || task == null) {
      return Future.error(const StorageException('Task is gone'));
    }
    final resolved = runtime.resolved;
    if (resolved != null) return Future.value(resolved);
    final resolving = runtime.resolving;
    if (resolving != null) return resolving;
    final future = _resolve(task, runtime);
    runtime.resolving = future;
    return future
        .then((stream) {
          runtime.resolved = stream;
          return stream;
        })
        .whenComplete(() => runtime.resolving = null);
  }

  Future<void> _runTask(String taskId) async {
    final runtime = _runtime[taskId];
    var task = _tasks[taskId];
    if (runtime == null || task == null) return;

    final store = _store(taskId);
    try {
      _setState(task, TaskState.resolving);
      final stream = await _ensureResolution(taskId);
      if (runtime.paused || runtime.cancelled) return;

      task = _tasks[taskId]!;
      _setState(task, TaskState.downloading);

      final plan = await _engine.resolvePlan(
        stream,
        qualityLabel: task.qualityLabel,
        cancel: runtime.cancel,
      );
      if (runtime.paused || runtime.cancelled) return;

      SegmentManifest? manifest;
      if (await store.manifestFile.exists()) {
        try {
          manifest = await store.readManifest();
        } on StorageException {
          manifest = null;
        }
      }
      manifest ??= await store.initialize(
        totalSegments: plan.segmentCount,
        episodeNumber: task.episodeNumber,
        episodeSessionId: task.episodeSessionId,
        audio: task.audio,
        qualityLabel: task.qualityLabel,
      );
      if (manifest.totalSegments != plan.segmentCount) {
        manifest = await store.initialize(
          totalSegments: plan.segmentCount,
          episodeNumber: task.episodeNumber,
          episodeSessionId: task.episodeSessionId,
          audio: task.audio,
          qualityLabel: task.qualityLabel,
        );
      }

      task = _tasks[taskId]!;
      _setState(
        task.copyWith(
          totalSegments: plan.segmentCount,
          completedSegments: manifest.completedSegments,
          failedSegments: manifest.failedSegments,
        ),
        TaskState.downloading,
      );

      await _downloadSegments(
        taskId: taskId,
        runtime: runtime,
        store: store,
        manifest: manifest,
        plan: plan,
        stream: stream,
      );
      if (runtime.paused || runtime.cancelled) return;

      task = _tasks[taskId]!;
      _setState(task, TaskState.assembling);
      final output = await _assemble(task, runtime, store, manifest);
      if (runtime.paused || runtime.cancelled) return;

      final completed = _tasks[taskId]!.copyWith(
        state: TaskState.completed,
        outputPath: output,
        completedSegments: manifest.totalSegments,
        failedSegments: 0,
        clearError: true,
      );
      _tasks[taskId] = completed;
      _runtime.remove(taskId);
      if (!runtime.settings.keepTemp) {
        await store.deleteTask();
      }
      await _persist();
      _emit();
      _maybeStopService();
    } on ChallengeRequiredException catch (error) {
      await _fail(taskId, error);
    } on AppException catch (error) {
      await _fail(taskId, error);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        final runtime = _runtime[taskId];
        if (runtime != null && !runtime.cancelled && !runtime.paused) {
          await _fail(
            taskId,
            NetworkException('Download cancelled', cause: error),
          );
        }
        return;
      }
      await _fail(taskId, NetworkException('Network failure', cause: error));
    } catch (error) {
      await _fail(taskId, StorageException('Download failed', cause: error));
    }
  }

  Future<StreamInfo> _resolve(DownloadTask task, _Runtime runtime) {
    return _animePahe.resolveStream(
      // The release model is reconstructed from the persisted task.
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
      cancel: runtime.cancel,
    );
  }

  Future<void> _downloadSegments({
    required String taskId,
    required _Runtime runtime,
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
        if (runtime.paused || runtime.cancelled) return;
        final slot = nextIndex++;
        if (slot >= pending.length) return;
        final index = pending[slot];
        try {
          final bytes = await _downloadSegment(
            runtime,
            plan,
            index,
            stream.headers,
          );
          if (runtime.paused || runtime.cancelled) return;
          final record = await store.writeSegment(index, bytes);
          manifest.segments[index] = record;
          await store.writeManifest(manifest);
          _updateProgress(taskId, manifest);
        } on ChallengeRequiredException {
          rethrow;
        } on AppException {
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
          _updateProgress(taskId, manifest);
          failure = true;
        }
      }
    }

    final workers = List.generate(runtime.settings.hlsWorkers, (_) => worker());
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
    _Runtime runtime,
    HlsPlan plan,
    int index,
    Map<String, String> headers,
  ) async {
    Object? lastError;
    for (var attempt = 1; attempt <= _segmentRetry.attempts; attempt++) {
      if (runtime.paused || runtime.cancelled) {
        throw const NetworkException('Download paused');
      }
      try {
        return await _engine.fetchSegment(
          plan,
          index,
          headers: headers,
          cancel: runtime.cancel,
        );
      } on ChallengeRequiredException {
        rethrow;
      } on AppException catch (error) {
        lastError = error;
        if (!runtime.settings.autoRetry) rethrow;
        if (attempt < _segmentRetry.attempts) {
          await _sleep(_segmentRetry.delayForAttempt(attempt, _random));
        }
      }
    }
    throw lastError is AppException
        ? lastError
        : const NetworkException('Segment failed');
  }

  void _updateProgress(String taskId, SegmentManifest manifest) {
    final task = _tasks[taskId];
    if (task == null) return;
    _tasks[taskId] = task.copyWith(
      completedSegments: manifest.completedSegments,
      failedSegments: manifest.failedSegments,
      updatedAt: _clock(),
    );
    _emit();
  }

  Future<Uri> _assemble(
    DownloadTask task,
    _Runtime runtime,
    SegmentStore store,
    SegmentManifest manifest,
  ) async {
    final ts = await store.readAllSegments(manifest.totalSegments);
    final mp4 = await _remux(Uint8List.fromList(ts));
    if (mp4.isEmpty) {
      throw const StorageException('Remux produced an empty MP4');
    }

    final animeDir = Directory(
      p.join(_libraryRoot.path, _sanitize(task.animeTitle)),
    );
    await animeDir.create(recursive: true);
    final name =
        'E${task.episodeNumber.toString().padLeft(3, '0')} - '
        '${task.audio.name.toUpperCase()}.mp4';
    final target = File(p.join(animeDir.path, name));
    final temp = File('${target.path}.tmp');
    final handle = await temp.open(mode: FileMode.write);
    try {
      await handle.writeFrom(mp4);
      await handle.flush();
    } finally {
      await handle.close();
    }
    await temp.rename(target.path);

    final length = await target.length();
    if (length <= 0) {
      throw const StorageException('Assembled MP4 is empty');
    }

    final publish = _publish;
    if (publish != null) {
      final folder = _sanitize(task.animeTitle);
      final published = await publish(
        target,
        folder: folder,
        mimeType: 'video/mp4',
      );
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

  Future<void> _fail(String taskId, AppException error) async {
    final task = _tasks[taskId];
    if (task == null) return;
    final runtime = _runtime[taskId];
    final paused = runtime?.paused ?? false;
    _runtime.remove(taskId);
    final next = paused
        ? task.copyWith(state: TaskState.paused, updatedAt: _clock())
        : task.copyWith(
            state: TaskState.failed,
            lastError: error.message,
            updatedAt: _clock(),
          );
    _tasks[taskId] = next;
    // Persist before the state becomes visible, so listeners never race the
    // write (and a kill right after a failure still shows the failure).
    await _persist();
    _emit();
  }

  void _setState(DownloadTask task, TaskState state) {
    _tasks[task.taskId] = task.copyWith(state: state, updatedAt: _clock());
    _emit();
  }

  void _emit() {
    if (_disposed) return;
    _controller.add(tasks);
  }

  void _maybeStopService() {
    if (_runtime.isEmpty) {
      _onAllDone?.call();
    }
  }

  /// Hook the foreground service layer sets to stop the service when the
  /// queue drains.
  void Function()? _onAllDone;

  set onAllTasksFinished(void Function()? callback) {
    _onAllDone = callback;
  }

  Future<void> _persist() => _registry.save(tasks);

  SegmentStore _store(String taskId) =>
      SegmentStore(root: _tasksRoot, taskId: taskId);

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
  CancelToken cancel = CancelToken();
  bool running = false;
  bool paused = false;
  bool cancelled = false;
  StreamInfo? resolved;
  Future<StreamInfo>? resolving;
}
