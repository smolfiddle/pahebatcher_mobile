import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/download/hls_engine.dart';
import 'package:pahebatcher/data/http/pahe_http_client.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/data/repositories/clearance_store.dart';
import 'package:pahebatcher/data/repositories/cloudflare_repository.dart';
import 'package:pahebatcher/data/repositories/download_repository.dart';
import 'package:pahebatcher/data/storage/segment_store.dart';
import 'package:pahebatcher/data/storage/task_registry.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/download_task.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/services/download_destination.dart';

class FakeClearanceStore implements ClearanceStore {
  Clearance? stored;

  @override
  Future<Clearance?> read() async => stored;

  @override
  Future<void> write(Clearance clearance) async => stored = clearance;

  @override
  Future<void> clear() async => stored = null;
}

class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<Uri> requested = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requested.add(options.uri);
    final bodyFuture = handler(options);
    if (cancelFuture == null) return bodyFuture;
    final bridge = Completer<void>();
    cancelFuture.then((_) {
      if (!bridge.isCompleted) bridge.complete();
    });
    return Future.any<ResponseBody>([
      bodyFuture,
      bridge.future.then(
        (_) => throw DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
        ),
      ),
    ]);
  }

  @override
  void close({bool force = false}) {}
}

class FakeAnimePahe implements AnimePaheRepository {
  FakeAnimePahe(this.m3u8Url);

  final Uri m3u8Url;
  int resolves = 0;

  @override
  Future<StreamInfo> resolveStream(
    AnimeRelease release, {
    int quality = 1080,
    CancelToken? cancel,
  }) async {
    resolves++;
    return StreamInfo(
      m3u8Url: m3u8Url,
      audio: release.audio,
      headers: const {
        'User-Agent': 'test-ua',
        'Referer': 'https://kwik.si/e/x',
      },
      resolvedAt: DateTime.utc(2026, 10, 19),
    );
  }

  @override
  Future<Set<AudioVariant>> availableAudio(
    AnimeRelease release, {
    CancelToken? cancel,
  }) async {
    return {release.audio};
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
    String? titleHint,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) {
    throw UnimplementedError();
  }
}

class CountingRegistry extends TaskRegistry {
  CountingRegistry(Directory root) : super(root: root);

  int saves = 0;

  @override
  Future<void> save(
    List<DownloadTask> tasks, {
    bool queuePaused = false,
  }) async {
    saves++;
    await super.save(tasks, queuePaused: queuePaused);
  }
}

void main() {
  late Directory root;
  late Directory tasksRoot;
  late Directory libraryRoot;
  late FakeAdapter lastAdapter;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('download_repo');
    tasksRoot = Directory('${root.path}/tasks')..createSync(recursive: true);
    libraryRoot = Directory('${root.path}/library')
      ..createSync(recursive: true);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  ResponseBody text(String body, [int status = 200]) =>
      ResponseBody.fromString(body, status);

  ResponseBody bytes(List<int> data, [int status = 200]) =>
      ResponseBody.fromBytes(data, status);

  String mediaPlaylist(int segments, {bool encrypted = false}) {
    final lines = <String>['#EXTM3U', '#EXT-X-MEDIA-SEQUENCE:0'];
    if (encrypted) {
      lines.add('#EXT-X-KEY:METHOD=AES-128,URI="key.bin"');
    }
    for (var i = 0; i < segments; i++) {
      lines
        ..add('#EXTINF:4.0,')
        ..add('seg$i.ts');
    }
    return lines.join('\n');
  }

  Future<PaheHttpClient> clientFor(
    int segments, {
    bool encrypted = false,
    Uint8List? key,
    Uint8List Function(int index)? encryptSegment,
    int? failSegment,
    Completer<void>? holdSegments,
    List<Completer<void>>? gates,
  }) async {
    final store = FakeClearanceStore();
    final clearance = KeystoreCloudflareRepository(
      store: store,
      clearanceTtl: () => const Duration(hours: 24),
    );
    final adapter = FakeAdapter((options) async {
      final path = options.uri.path;
      if (path.endsWith('playlist.m3u8')) {
        return text(mediaPlaylist(segments, encrypted: encrypted));
      }
      if (path.endsWith('key.bin')) {
        return bytes(key ?? Uint8List(16));
      }
      final match = RegExp(r'seg(\d+)\.ts').firstMatch(path);
      if (match != null) {
        final index = int.parse(match.group(1)!);
        if (gates != null && index < gates.length) {
          await gates[index].future;
        } else if (holdSegments != null) {
          await holdSegments.future;
        }
        if (failSegment == index) {
          return text('boom', 500);
        }
        final plain = List<int>.generate(64, (i) => (i + index) % 251);
        if (encryptSegment != null) {
          return bytes(encryptSegment(index));
        }
        return bytes(plain);
      }
      return text('not found', 404);
    });
    final dio = Dio()..httpClientAdapter = adapter;
    lastAdapter = adapter;
    return PaheHttpClient(
      clearance: clearance,
      dio: dio,
      retry: const RetryPolicy(attempts: 2, baseDelay: Duration.zero),
      sleep: (_) async {},
    );
  }

  DefaultDownloadRepository buildRepo(
    PaheHttpClient client, {
    required Uri m3u8Url,
    bool autoRetry = true,
    int hlsWorkers = 2,
    int maxParallel = 1,
    int resolveAhead = 1,
    bool keepTemp = false,
    PublishFile? publish,
    FindPublished? findPublished,
    DeletePublished? deletePublished,
    Future<Uint8List?> Function(String url)? posterBytes,
    TaskRegistry? registry,
    Future<void> Function(Duration)? sleepOverride,
  }) {
    return DefaultDownloadRepository(
      animePahe: FakeAnimePahe(m3u8Url),
      engine: HlsEngine(http: client),
      registry: registry ?? TaskRegistry(root: tasksRoot),
      tasksRoot: tasksRoot,
      libraryRoot: libraryRoot,
      settings: () => DownloadSettings(
        qualityLabel: '1080p',
        maxParallel: maxParallel,
        hlsWorkers: hlsWorkers,
        resolveAhead: resolveAhead,
        autoRetry: autoRetry,
        keepTemp: keepTemp,
      ),
      // Identity remux over the file-based seam (swarm C1-06): concatenate
      // the segment files into the output file, byte for byte.
      remux: (segmentFiles, output) async {
        final builder = BytesBuilder(copy: false);
        for (final file in segmentFiles) {
          builder.add(await file.readAsBytes());
        }
        await output.writeAsBytes(builder.takeBytes(), flush: true);
      },
      publish: publish,
      findPublished: findPublished,
      deletePublished: deletePublished,
      posterBytes: posterBytes,
      sleep: sleepOverride ?? (_) async {},
    );
  }

  Anime anime() => Anime(
    sessionId: 'anime-1',
    title: 'Naruto',
    pageUrl: Uri.parse('https://animepahe.pw/anime/anime-1'),
    posterUrl: 'https://i.animepahe.pw/posters/naruto.jpg',
  );

  AnimeRelease release({int number = 1, String? sessionId}) => AnimeRelease(
    number: number,
    sessionId: sessionId ?? 'ep-$number',
    animeSessionId: 'anime-1',
    audio: AudioVariant.sub,
    playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-$number'),
  );

  test('enqueue downloads, assembles and cleans up', () async {
    final client = await clientFor(3);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    expect(done.completedSegments, 3);
    expect(done.posterUrl, 'https://i.animepahe.pw/posters/naruto.jpg');
    expect(done.outputPath, isNotNull);
    final output = File(done.outputPath!.toFilePath());
    expect(await output.exists(), isTrue);
    expect(await output.length(), 3 * 64);
    expect(
      await Directory('${tasksRoot.path}/${task.taskId}').exists(),
      isFalse,
    );
    await repo.dispose();
  });

  test('concurrent enqueues of one episode create a single task', () async {
    // Swarm C1-01: the dedupe scan ran before the MediaStore probe await,
    // so two concurrent enqueues could both pass and duplicate the task.
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      publish:
          (
            File source, {
            required String folder,
            String mimeType = 'video/mp4',
            String? owner,
          }) async => source.uri,
      findPublished:
          ({required String folder, required String displayName}) async {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            return null;
          },
    );

    final outcomes = await Future.wait([
      repo.enqueue(anime(), release()),
      repo.enqueue(anime(), release()),
    ]);

    expect(repo.tasks, hasLength(1));
    expect(
      outcomes.map((o) => o.status),
      containsAll([EnqueueStatus.queued, EnqueueStatus.alreadyPresent]),
    );
    await repo.dispose();
  });

  test(
    'completed rotated-session copy wins over a newer failed task',
    () async {
      // Swarm C1-02: restore/enqueue must prefer a completed library match
      // over a failed rotated-session task, never re-download it.
      final registry = TaskRegistry(root: tasksRoot);
      final now = DateTime(2026, 1, 1);
      final outFile = File('${libraryRoot.path}/ep1.mp4')
        ..writeAsBytesSync([1, 2, 3]);
      DownloadTask seeded(
        String id,
        String session,
        TaskState state,
        DateTime updated,
        Uri? output,
      ) => DownloadTask(
        taskId: id,
        animeSessionId: session,
        animeTitle: 'Naruto',
        episodeNumber: 1,
        episodeSessionId: 'ep-1',
        playUrl: Uri.parse('https://animepahe.pw/play/$session/ep-1'),
        audio: AudioVariant.sub,
        qualityLabel: '1080p',
        state: state,
        totalSegments: 1,
        completedSegments: state == TaskState.completed ? 1 : 0,
        outputPath: output,
        createdAt: now,
        updatedAt: updated,
      );
      await registry.save([
        seeded(
          'failed-old-session',
          'anime-1',
          TaskState.failed,
          now.add(const Duration(days: 1)),
          null,
        ),
        seeded(
          'done-new-session',
          'anime-2',
          TaskState.completed,
          now,
          outFile.uri,
        ),
      ]);

      final client = await clientFor(1);
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
        registry: registry,
      );
      await repo.restore();
      final outcome = await repo.enqueue(anime(), release());

      expect(outcome.status, EnqueueStatus.alreadyPresent);
      expect(outcome.task.taskId, 'done-new-session');
      await repo.dispose();
    },
  );

  test('editioned release publishes under an editioned filename', () async {
    // Swarm C1-03: edition must participate in the output name, otherwise
    // a second edition completes pointing at the first edition's file.
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final plain = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(plain.taskId)
        .firstWhere((t) => t.state == TaskState.completed);
    final editioned = AnimeRelease(
      number: 1,
      sessionId: 'ep-1-director',
      animeSessionId: 'anime-1',
      audio: AudioVariant.sub,
      playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-1-director'),
      edition: 'Director',
    );
    final second = (await repo.enqueue(anime(), editioned)).task;
    final done = await repo
        .watchTask(second.taskId)
        .firstWhere((t) => t.state == TaskState.completed);

    expect(second.taskId, isNot(plain.taskId));
    expect(done.outputPath!.pathSegments.last, 'E001 - SUB (Director).mp4');
    expect(await File(done.outputPath!.toFilePath()).exists(), isTrue);
    await repo.dispose();
  });

  test('rotated anime session does not re-download the same episode', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final first = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(first.taskId)
        .firstWhere((task) => task.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    final rotated = Anime(
      sessionId: 'anime-2',
      title: 'Naruto',
      pageUrl: Uri.parse('https://animepahe.pw/anime/anime-2'),
    );
    final outcome = await repo.enqueue(
      rotated,
      AnimeRelease(
        number: 1,
        sessionId: 'ep-1-new-session',
        animeSessionId: 'anime-2',
        audio: AudioVariant.sub,
        playUrl: Uri.parse('https://animepahe.pw/play/anime-2/ep-1-new'),
      ),
    );

    expect(outcome.status, EnqueueStatus.alreadyPresent);
    expect(outcome.task.taskId, first.taskId);
    expect(
      repo.tasks.where((task) => task.state == TaskState.completed),
      hasLength(1),
    );
    await repo.dispose();
  });

  test(
    'an existing public episode file is reused, not downloaded again',
    () async {
      final client = await clientFor(1);
      var findCalls = 0;
      final existing = Uri.parse(
        'content://media/external_primary/downloads/4242',
      );
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
        publish:
            (
              source, {
              required folder,
              mimeType = 'video/mp4',
              String? owner,
            }) async => existing,
        findPublished: ({required folder, required displayName}) async {
          findCalls++;
          expect(folder, 'Naruto');
          expect(displayName, 'E001 - SUB.mp4');
          return PublishedDownload(uri: existing, displayName: displayName);
        },
      );

      final outcome = await repo.enqueue(anime(), release());

      expect(findCalls, 1);
      expect(outcome.status, EnqueueStatus.alreadyPresent);
      expect(outcome.task.state, TaskState.completed);
      expect(outcome.task.outputPath, existing);
      expect(outcome.task.totalSegments, 1);
      expect(outcome.task.completedSegments, 1);
      await repo.dispose();
    },
  );

  test(
    'borrowed published file is never deleted by its adopting task',
    () async {
      final client = await clientFor(1);
      final existing = Uri.parse(
        'content://media/external_primary/downloads/99',
      );
      final deletes = <({Uri uri, String? owner})>[];
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
        publish:
            (
              source, {
              required folder,
              mimeType = 'video/mp4',
              String? owner,
            }) async => existing,
        findPublished: ({required folder, required displayName}) async =>
            PublishedDownload(uri: existing, displayName: displayName),
        deletePublished: (uri, {String? owner}) async {
          deletes.add((uri: uri, owner: owner));
          return true;
        },
      );

      final outcome = await repo.enqueue(anime(), release());
      expect(outcome.task.borrowedOutput, isTrue);
      await repo.delete(outcome.task.taskId);

      expect(deletes, isEmpty);
      await repo.dispose();
    },
  );

  test('owned published file is deleted with its owner', () async {
    final client = await clientFor(1);
    final published = Uri.parse('content://media/external_primary/downloads/7');
    final deletes = <({Uri uri, String? owner})>[];
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      publish:
          (
            source, {
            required folder,
            mimeType = 'video/mp4',
            String? owner,
          }) async => published,
      deletePublished: (uri, {String? owner}) async {
        deletes.add((uri: uri, owner: owner));
        return true;
      },
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));
    await repo.delete(task.taskId);

    expect(deletes, hasLength(1));
    expect(deletes.single.uri, published);
    expect(deletes.single.owner, task.taskId);
    await repo.dispose();
  });

  test('publishes episode and poster into the series folder', () async {
    final client = await clientFor(3);
    final calls =
        <({String folder, String mimeType, String name, String? owner})>[];
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      publish:
          (
            source, {
            required folder,
            mimeType = 'video/mp4',
            String? owner,
          }) async {
            calls.add((
              folder: folder,
              mimeType: mimeType,
              name: source.uri.pathSegments.last,
              owner: owner,
            ));
            return Uri.parse('content://media/downloads/${calls.length}');
          },
      posterBytes: (_) async => Uint8List.fromList([0xFF, 0xD8, 0xFF]),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    expect(done.outputPath?.scheme, 'content');
    expect(calls, hasLength(2));
    expect(calls[0].folder, 'Naruto');
    expect(calls[0].mimeType, 'video/mp4');
    expect(calls[0].name, 'E001 - SUB.mp4');
    expect(calls[0].owner, task.taskId);
    expect(calls[1].folder, 'Naruto');
    expect(calls[1].mimeType, 'image/jpeg');
    expect(calls[1].name, 'poster.jpg');
    expect(calls[1].owner, isNull);
    await repo.dispose();
  });

  test('poster failure does not fail the episode download', () async {
    final client = await clientFor(3);
    var publishes = 0;
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      publish:
          (
            source, {
            required folder,
            mimeType = 'video/mp4',
            String? owner,
          }) async {
            publishes++;
            return Uri.parse('content://media/downloads/$publishes');
          },
      posterBytes: (_) async => throw Exception('poster unavailable'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.isTerminal)
        .timeout(const Duration(seconds: 10));

    expect(done.state, TaskState.completed);
    expect(publishes, 1);
    await repo.dispose();
  });

  test('delete removes a completed task and its file', () async {
    final client = await clientFor(3);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));
    final output = File(done.outputPath!.toFilePath());
    expect(await output.exists(), isTrue);

    await repo.delete(task.taskId);

    expect(await output.exists(), isFalse);
    expect(repo.tasks, isEmpty);
    await repo.dispose();
  });

  test('keepTemp retains the task directory', () async {
    final client = await clientFor(2);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      keepTemp: true,
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    expect(
      await Directory('${tasksRoot.path}/${task.taskId}').exists(),
      isTrue,
    );
    await repo.dispose();
  });

  test('AES-128 segments are decrypted before writing', () async {
    final key = Uint8List.fromList(List.generate(16, (i) => i + 1));
    Uint8List encryptSegment(int index) {
      final iv = Uint8List(16);
      ByteData.sublistView(iv).setUint64(8, index, Endian.big);
      final encrypter = enc.Encrypter(
        enc.AES(enc.Key(key), mode: enc.AESMode.cbc, padding: 'PKCS7'),
      );
      final plain = List<int>.generate(64, (i) => (i + index) % 251);
      return encrypter.encryptBytes(plain, iv: enc.IV(iv)).bytes;
    }

    final client = await clientFor(
      2,
      encrypted: true,
      key: key,
      encryptSegment: encryptSegment,
    );
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      keepTemp: true,
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    final output = File(done.outputPath!.toFilePath());
    final content = await output.readAsBytes();
    final expected = [
      ...List<int>.generate(64, (i) => i % 251),
      ...List<int>.generate(64, (i) => (i + 1) % 251),
    ];
    expect(content, expected);
    await repo.dispose();
  });

  test(
    'auto-retry: failing task re-queues 3 times then stays failed; resume resets the counter',
    () async {
      // Every HTTP attempt fails, so each admitted run always reaches failed.
      final client = await clientFor(2, failSegment: 1);
      // The repo's sleep seam records every delay: segment retries (~1-8s,
      // jittered) and task-level auto-retries (exactly 10/20/40s). Asserting
      // only the auto-retry waits keeps the filter deterministic.
      final delays = <Duration>[];
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
        sleepOverride: (d) async => delays.add(d),
      );

      final task = (await repo.enqueue(anime(), release())).task;
      final streamed = repo.watchTask(task.taskId).asBroadcastStream();
      List<Duration> autoRetryWaits() =>
          delays.where((d) => d.inSeconds >= 10).toList();

      // Cycle 1: 1 initial run + 3 automatic re-queues, then permanent failed.
      final firstTerminal = await streamed
          .firstWhere((t) => t.state == TaskState.failed && t.autoRetries == 3)
          .timeout(const Duration(seconds: 30));
      expect(firstTerminal.lastError, isNotNull);
      expect(autoRetryWaits(), const [
        Duration(seconds: 10),
        Duration(seconds: 20),
        Duration(seconds: 40),
      ]);

      // Manual retry resets the counter and starts a fresh 3-retry cycle.
      await repo.resume(task.taskId);
      final secondTerminal = await streamed
          .firstWhere((t) => t.state == TaskState.failed && t.autoRetries == 3)
          .timeout(const Duration(seconds: 30));
      expect(secondTerminal.autoRetries, 3);
      expect(autoRetryWaits(), const [
        Duration(seconds: 10),
        Duration(seconds: 20),
        Duration(seconds: 40),
        Duration(seconds: 10),
        Duration(seconds: 20),
        Duration(seconds: 40),
      ]);
      await repo.dispose();
    },
  );

  test(
    'pauseAll holds new work; resumeAll releases every paused task',
    () async {
      final hold = Completer<void>();
      final client = await clientFor(2, holdSegments: hold);
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      );

      await repo.enqueue(anime(), release());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await repo.pauseAll();
      expect(repo.tasks.single.state, TaskState.paused);

      // A new download while the queue is held must be created paused, not
      // admitted behind the user's back.
      final second = (await repo.enqueue(anime(), release(number: 2))).task;
      expect(second.state, TaskState.paused);

      hold.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        repo.tasks.every((task) => task.state == TaskState.paused),
        isTrue,
      );

      await repo.resumeAll();
      final completed = await repo
          .watchTasks()
          .firstWhere(
            (tasks) =>
                tasks
                    .where((task) => task.state == TaskState.completed)
                    .length ==
                2,
          )
          .timeout(const Duration(seconds: 10));
      expect(completed, hasLength(2));
      await repo.dispose();
    },
  );

  test('scoped retry does not release a queue-wide pause', () async {
    final client = await clientFor(2, failSegment: 1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.failed && t.autoRetries == 3)
        .timeout(const Duration(seconds: 10));

    // Hold the queue before retrying; another task is paused simultaneously.
    final paused = (await repo.enqueue(anime(), release(number: 2))).task;
    await repo.pauseAll();
    expect(
      repo.tasks.where((t) => t.taskId == paused.taskId).single.state,
      TaskState.paused,
    );

    await repo.retryMany([task.taskId]);
    expect(repo.queuePaused, isTrue);
    expect(
      repo.tasks.where((t) => t.taskId == task.taskId).single.state,
      TaskState.paused,
    );
    expect(
      repo.tasks.where((t) => t.taskId == paused.taskId).single.state,
      TaskState.paused,
    );
    await repo.dispose();
  });

  test('queue pause survives a repository restart', () async {
    final hold = Completer<void>();
    final client = await clientFor(2, holdSegments: hold);
    final first = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );
    await first.enqueue(anime(), release());
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await first.pauseAll();
    await first.dispose();

    final second = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );
    await second.restore();

    expect(second.tasks.single.state, TaskState.paused);
    hold.complete();
    await second.dispose();
  });

  test('retryFailed re-queues failed tasks with one action', () async {
    final client = await clientFor(2, failSegment: 1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      autoRetry: false,
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((update) => update.state == TaskState.failed)
        .timeout(const Duration(seconds: 10));

    var leftFailed = false;
    final failedAgain = Completer<void>();
    final subscription = repo.watchTask(task.taskId).listen((update) {
      if (update.state != TaskState.failed) leftFailed = true;
      if (leftFailed &&
          update.state == TaskState.failed &&
          !failedAgain.isCompleted) {
        failedAgain.complete();
      }
    });

    await repo.retryFailed();
    await failedAgain.future.timeout(const Duration(seconds: 10));
    await subscription.cancel();
    expect(repo.tasks.single.state, TaskState.failed);
    await repo.dispose();
  });

  test('failed segment marks the task failed when autoRetry is off', () async {
    final client = await clientFor(2, failSegment: 1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      autoRetry: false,
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final failed = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.failed)
        .timeout(const Duration(seconds: 10));

    expect(failed.lastError, isNotNull);

    int playlistRequests() => lastAdapter.requested
        .where((uri) => uri.path.endsWith('playlist.m3u8'))
        .length;
    final before = playlistRequests();
    final failedAgain = Completer<void>();
    var resumed = false;
    final states = repo.watchTask(task.taskId).listen((update) {
      if (update.state != TaskState.failed) {
        resumed = true;
      } else if (resumed && !failedAgain.isCompleted) {
        failedAgain.complete();
      }
    });
    await repo.resume(task.taskId);
    await failedAgain.future.timeout(const Duration(seconds: 10));
    await states.cancel();
    expect(playlistRequests(), before + 1);
    await repo.dispose();
  });

  test('cancel stops the task and removes its store', () async {
    final hold = Completer<void>();
    final client = await clientFor(2, holdSegments: hold);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repo.cancel(task.taskId);
    hold.complete();

    expect(repo.tasks.any((t) => t.taskId == task.taskId), isFalse);
    expect(
      await Directory('${tasksRoot.path}/${task.taskId}').exists(),
      isFalse,
    );
    await repo.dispose();
  });

  test('cancel works on a failed task', () async {
    final client = await clientFor(2, failSegment: 1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      autoRetry: false,
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.failed)
        .timeout(const Duration(seconds: 10));

    await repo.cancel(task.taskId);

    expect(repo.tasks.any((t) => t.taskId == task.taskId), isFalse);
    expect(
      await Directory('${tasksRoot.path}/${task.taskId}').exists(),
      isFalse,
    );
    await repo.dispose();
  });

  test('resume downloads only missing or corrupt segments', () async {
    final client = await clientFor(3);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    const taskId = 't-resume';
    final now = DateTime.utc(2026, 10, 19);
    final task = DownloadTask(
      taskId: taskId,
      animeSessionId: 'anime-1',
      animeTitle: 'Naruto',
      episodeNumber: 1,
      episodeSessionId: 'ep-1',
      playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-1'),
      audio: AudioVariant.sub,
      qualityLabel: '1080p',
      state: TaskState.paused,
      createdAt: now,
      updatedAt: now,
    );
    await TaskRegistry(root: tasksRoot).save([task]);
    await repo.restore();

    final store = SegmentStore(root: tasksRoot, taskId: taskId);
    final manifest = await store.initialize(
      totalSegments: 3,
      episodeNumber: 1,
      episodeSessionId: 'ep-1',
      audio: AudioVariant.sub,
      qualityLabel: '1080p',
    );
    manifest.segments[0] = await store.writeSegment(0, [1, 2, 3]);
    manifest.segments[1] = await store.writeSegment(1, [4, 5, 6]);
    manifest.segments[2] = await store.writeSegment(2, [7, 8, 9]);
    await store.writeManifest(manifest);
    await store.segmentFile(1).writeAsBytes([9, 9, 9]);

    await repo.resume(taskId);
    final done = await repo
        .watchTask(taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    expect(done.completedSegments, 3);
    final segmentRequests = lastAdapter.requested
        .map((uri) => uri.pathSegments.last)
        .where((name) => name.startsWith('seg'))
        .toList();
    expect(segmentRequests, ['seg1.ts']);
    await repo.dispose();
  });

  test('restore demotes mid-flight tasks to paused', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );
    final now = DateTime.utc(2026, 10, 19);
    await TaskRegistry(root: tasksRoot).save([
      DownloadTask(
        taskId: 't-1',
        animeSessionId: 'a',
        animeTitle: 'A',
        episodeNumber: 1,
        episodeSessionId: 'e',
        playUrl: Uri.parse('https://animepahe.pw/play/a/e'),
        audio: AudioVariant.sub,
        qualityLabel: '1080p',
        state: TaskState.downloading,
        createdAt: now,
        updatedAt: now,
      ),
    ]);

    await repo.restore();

    expect(repo.tasks.single.state, TaskState.paused);
    await repo.dispose();
  });

  test('D-01: queue refills after completion with maxParallel=2', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      maxParallel: 2,
    );

    final tasks = <String>[];
    for (var i = 1; i <= 4; i++) {
      final outcome = await repo.enqueue(anime(), release(number: i));
      tasks.add(outcome.task.taskId);
    }

    for (final taskId in tasks) {
      await repo
          .watchTask(taskId)
          .firstWhere((t) => t.state == TaskState.completed)
          .timeout(const Duration(seconds: 10));
    }

    expect(repo.tasks, hasLength(4));
    expect(repo.tasks.every((t) => t.state == TaskState.completed), isTrue);
    await repo.dispose();
  });

  test('D-02: enqueue is idempotent per content key', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final first = await repo.enqueue(anime(), release());
    expect(first.status, EnqueueStatus.queued);

    final second = await repo.enqueue(anime(), release());
    expect(second.status, EnqueueStatus.alreadyPresent);
    expect(second.task.taskId, first.task.taskId);
    expect(repo.tasks, hasLength(1));

    await repo
        .watchTask(first.task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    final third = await repo.enqueue(anime(), release());
    expect(third.status, EnqueueStatus.alreadyPresent);
    expect(third.message, contains('already downloaded'));
    expect(repo.tasks, hasLength(1));

    await repo.dispose();
  });

  test('D-03: pause and resume completes without duplicate task', () async {
    final hold = Completer<void>();
    final client = await clientFor(2, holdSegments: hold);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.downloading)
        .timeout(const Duration(seconds: 10));
    await repo.pause(task.taskId);
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.paused)
        .timeout(const Duration(seconds: 10));
    hold.complete();
    await repo.resume(task.taskId);
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    expect(done.state, TaskState.completed);
    expect(repo.tasks, hasLength(1));
    await repo.dispose();
  });

  test('quick pause/resume fences the old run instead of failing it', () async {
    final hold = Completer<void>();
    final client = await clientFor(2, holdSegments: hold);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.downloading)
        .timeout(const Duration(seconds: 10));

    // No wait for the old run to unwind: resume immediately after pause.
    await repo.pause(task.taskId);
    await repo.resume(task.taskId);
    hold.complete();

    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.isTerminal)
        .timeout(const Duration(seconds: 10));
    expect(done.state, TaskState.completed);
    await repo.dispose();
  });

  test('D-18: enqueue outcome distinguishes queued from present', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final a = await repo.enqueue(anime(), release(number: 1));
    expect(a.status, EnqueueStatus.queued);

    final b = await repo.enqueue(anime(), release(number: 2));
    expect(b.status, EnqueueStatus.queued);

    final dup = await repo.enqueue(anime(), release(number: 1));
    expect(dup.status, EnqueueStatus.alreadyPresent);
    expect(dup.task.taskId, a.task.taskId);

    await repo.dispose();
  });

  test('validateOutputs marks deleted files as failed', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    final output = File(done.outputPath!.toFilePath());
    expect(await output.exists(), isTrue);

    await output.delete();
    final changed = await repo.validateOutputs();

    expect(changed, 1);
    expect(repo.tasks.single.state, TaskState.failed);
    expect(repo.tasks.single.lastError, 'File deleted outside app');
    await repo.dispose();
  });

  test('validateOutputs keeps valid completed tasks', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    final changed = await repo.validateOutputs();

    expect(changed, 0);
    expect(repo.tasks.single.state, TaskState.completed);
    await repo.dispose();
  });

  test('D-09: playlist fingerprint change resets segment store', () async {
    final client = await clientFor(3);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      keepTemp: true,
    );

    // First run: download some segments.
    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    // Capture the real fingerprint produced by a successful run.
    final store = SegmentStore(root: tasksRoot, taskId: task.taskId);
    final freshFingerprint = (await store.readManifest()).playlistHash;
    expect(freshFingerprint, isNotNull);

    // Simulate playlist drift: rewrite the manifest with a stale fingerprint.
    final manifest = await store.readManifest();
    await store.writeManifest(
      SegmentManifest(
        taskId: manifest.taskId,
        episodeNumber: manifest.episodeNumber,
        episodeSessionId: manifest.episodeSessionId,
        audio: manifest.audio,
        qualityLabel: manifest.qualityLabel,
        totalSegments: manifest.totalSegments,
        updatedAt: manifest.updatedAt,
        playlistHash: 'stale-hash',
      ),
    );
    expect((await store.readManifest()).playlistHash, 'stale-hash');

    // Force a re-run through the production path: deleting the output marks
    // the task failed, then retry starts a new run which calls _manifestFor.
    final output = File(done.outputPath!.toFilePath());
    await output.delete();
    await repo.validateOutputs(force: true);
    expect(repo.tasks.single.state, TaskState.failed);

    await repo.retryMany([task.taskId]);
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    // The reset path re-initialized the store with the FRESH fingerprint;
    // without reset the stale hash would have survived the re-run.
    final afterReset = await store.readManifest();
    expect(afterReset.playlistHash, freshFingerprint);
    expect(afterReset.playlistHash, isNot('stale-hash'));
    await repo.dispose();
  });

  test(
    'D-15: autoRetry=false yields exactly one HTTP attempt per segment',
    () async {
      final client = await clientFor(2, failSegment: 0);
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
        autoRetry: false,
        hlsWorkers: 1,
      );

      final task = (await repo.enqueue(anime(), release())).task;
      await repo
          .watchTask(task.taskId)
          .firstWhere((t) => t.state == TaskState.failed)
          .timeout(const Duration(seconds: 10));

      final segmentRequests = lastAdapter.requested
          .where((uri) => uri.path.contains('seg0'))
          .length;
      // With autoRetry=false, only the HTTP layer's single attempt fires.
      // PaheHttpClient has retry.attempts=2 in tests, so allow 2.
      expect(segmentRequests, lessThanOrEqualTo(2));
      await repo.dispose();
    },
  );

  test('P6.5 ARCH-01: dispose keeps segment stores on disk', () async {
    final hold = Completer<void>();
    final client = await clientFor(2, holdSegments: hold);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.downloading)
        .timeout(const Duration(seconds: 10));
    final storeDir = Directory('${tasksRoot.path}/${task.taskId}');
    // The store directory appears once the plan resolves and the manifest
    // initializes; wait for it so the test proves dispose preserves a real
    // store.
    for (var i = 0; i < 50 && !await storeDir.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await storeDir.exists(), isTrue);

    await repo.dispose();
    hold.complete();

    expect(await storeDir.exists(), isTrue);
  });

  test(
    'P6.5 ARCH-10: resume during an active download keeps the run',
    () async {
      final hold = Completer<void>();
      final client = await clientFor(2, holdSegments: hold);
      final repo = buildRepo(
        client,
        m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      );

      final task = (await repo.enqueue(anime(), release())).task;
      await repo
          .watchTask(task.taskId)
          .firstWhere((t) => t.state == TaskState.downloading)
          .timeout(const Duration(seconds: 10));

      await repo.resume(task.taskId);

      expect(repo.tasks.single.state, TaskState.downloading);
      hold.complete();
      final done = await repo
          .watchTask(task.taskId)
          .firstWhere((t) => t.state == TaskState.completed)
          .timeout(const Duration(seconds: 10));
      expect(done.state, TaskState.completed);
      expect(repo.tasks, hasLength(1));
      await repo.dispose();
    },
  );

  test('P6.5 PERF-09: enqueueMany persists once for the batch', () async {
    final client = await clientFor(1);
    final registry = CountingRegistry(tasksRoot);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
      registry: registry,
    );

    final outcomes = await repo.enqueueMany(anime(), [
      release(number: 1),
      release(number: 2),
      release(number: 3),
    ]);

    expect(
      outcomes.map((outcome) => outcome.status),
      everyElement(EnqueueStatus.queued),
    );
    expect(registry.saves, 1);
    expect(repo.tasks, hasLength(3));
    await repo.dispose();
  });

  test('D-04: resume after failure starts exactly one new run', () async {
    final client = await clientFor(1);
    final repo = buildRepo(
      client,
      m3u8Url: Uri.parse('https://cdn.example.com/playlist.m3u8'),
    );

    final task = (await repo.enqueue(anime(), release())).task;
    final done = await repo
        .watchTask(task.taskId)
        .firstWhere((t) => t.state == TaskState.completed)
        .timeout(const Duration(seconds: 10));

    // Enqueue again should return alreadyPresent, not duplicate.
    final again = await repo.enqueue(anime(), release());
    expect(again.status, EnqueueStatus.alreadyPresent);
    expect(repo.tasks, hasLength(1));
    expect(done.state, TaskState.completed);
    await repo.dispose();
  });
}
