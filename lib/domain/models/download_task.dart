import '../title_key.dart';
import 'audio_variant.dart';

/// Lifecycle of a download task (spec 5.2).
enum TaskState {
  queued,
  resolving,
  downloading,
  assembling,
  completed,
  paused,
  failed,
  cancelled,
}

enum SegmentState { pending, done, failed }

class SegmentRecord {
  const SegmentRecord({
    required this.index,
    required this.bytes,
    required this.sha256,
    required this.state,
  });

  static SegmentRecord? tryParse(Map<String, dynamic> json) {
    final rawIndex = json['index'];
    if (rawIndex is! int) return null;
    final rawBytes = json['bytes'];
    final rawSha = json['sha256'];
    return SegmentRecord(
      index: rawIndex,
      bytes: rawBytes is num ? rawBytes.toInt() : 0,
      sha256: rawSha is String ? rawSha : '',
      state: SegmentState.values.firstWhere(
        (value) => value.name == json['state'],
        orElse: () => SegmentState.pending,
      ),
    );
  }

  final int index;
  final int bytes;
  final String sha256;
  final SegmentState state;

  Map<String, dynamic> toJson() => {
    'index': index,
    'bytes': bytes,
    'sha256': sha256,
    'state': state.name,
  };

  SegmentRecord copyWith({int? bytes, String? sha256, SegmentState? state}) {
    return SegmentRecord(
      index: index,
      bytes: bytes ?? this.bytes,
      sha256: sha256 ?? this.sha256,
      state: state ?? this.state,
    );
  }
}

class DownloadTask {
  const DownloadTask({
    required this.taskId,
    required this.animeSessionId,
    required this.animeTitle,
    required this.episodeNumber,
    required this.episodeSessionId,
    required this.playUrl,
    required this.audio,
    required this.qualityLabel,
    required this.state,
    required this.createdAt,
    required this.updatedAt,
    this.edition,
    this.posterUrl,
    this.totalSegments = 0,
    this.completedSegments = 0,
    this.failedSegments = 0,
    this.outputPath,
    this.lastError,
    this.queueSequence,
    this.playlistHash,
    this.retryAfter,
    this.runGeneration = 0,
    this.autoRetries = 0,
    this.borrowedOutput = false,
  });

  /// Parses one persisted task. Returns null only when the identity fields
  /// are unusable; every other field falls back to a safe default so one
  /// malformed row can never take down the whole registry (audit N1).
  static DownloadTask? tryParse(Map<String, dynamic> json) {
    final taskId = json['taskId'];
    if (taskId is! String || taskId.isEmpty) return null;
    final rawCreatedAt = json['createdAt'];
    final rawUpdatedAt = json['updatedAt'];
    final createdAt = rawCreatedAt is String
        ? DateTime.tryParse(rawCreatedAt)
        : null;
    if (createdAt == null) return null;
    final updatedAt = rawUpdatedAt is String
        ? DateTime.tryParse(rawUpdatedAt)
        : null;
    // Every field is type-checked (swarm C1-05): a wrong-typed value in one
    // row must degrade to a safe default, never throw out of tryParse and
    // take the whole registry with it.
    String stringField(String key, [String fallback = '']) {
      final value = json[key];
      return value is String ? value : fallback;
    }

    int intField(String key, [int fallback = 0]) {
      final value = json[key];
      return value is num ? value.toInt() : fallback;
    }

    final rawPlayUrl = json['playUrl'];
    return DownloadTask(
      taskId: taskId,
      animeSessionId: stringField('animeSessionId'),
      animeTitle: stringField('animeTitle'),
      posterUrl: json['posterUrl'] is String
          ? json['posterUrl'] as String
          : null,
      episodeNumber: intField('episodeNumber'),
      episodeSessionId: stringField('episodeSessionId'),
      edition: json['edition'] is String ? json['edition'] as String : null,
      playUrl:
          Uri.tryParse(rawPlayUrl is String ? rawPlayUrl : '') ??
          Uri.parse('https://animepahe.pw/'),
      audio: AudioVariant.values.firstWhere(
        (value) => value.name == json['audio'],
        orElse: () => AudioVariant.sub,
      ),
      qualityLabel: stringField('qualityLabel', '1080p'),
      state: TaskState.values.firstWhere(
        (value) => value.name == json['state'],
        orElse: () => TaskState.queued,
      ),
      totalSegments: intField('totalSegments'),
      completedSegments: intField('completedSegments'),
      failedSegments: intField('failedSegments'),
      outputPath: json['outputPath'] is String
          ? Uri.tryParse(json['outputPath'] as String)
          : null,
      lastError: json['lastError'] is String
          ? json['lastError'] as String
          : null,
      queueSequence: json['queueSequence'] is num
          ? (json['queueSequence'] as num).toInt()
          : null,
      playlistHash: json['playlistHash'] is String
          ? json['playlistHash'] as String
          : null,
      retryAfter: json['retryAfter'] is String
          ? DateTime.tryParse(json['retryAfter'] as String)
          : null,
      runGeneration: intField('runGeneration'),
      autoRetries: intField('autoRetries'),
      // A task that adopted an existing published file must never delete it:
      // the file belongs to another task (2026-12-01 owner-safety fix).
      borrowedOutput: json['borrowedOutput'] == true,
      createdAt: createdAt,
      updatedAt: updatedAt ?? createdAt,
    );
  }

  final String taskId;
  final String animeSessionId;
  final String animeTitle;
  final String? posterUrl;
  final int episodeNumber;
  final String episodeSessionId;

  /// Release edition carried from the API; part of the content identity
  /// (P6.5 ARCH-05). Null on legacy rows and on the common no-edition case.
  final String? edition;
  final Uri playUrl;
  final AudioVariant audio;
  final String qualityLabel;
  final TaskState state;
  final int totalSegments;
  final int completedSegments;
  final int failedSegments;
  final Uri? outputPath;
  final String? lastError;

  /// Monotonic admission order assigned at creation (INV-S4, INV-S15).
  /// Null for legacy rows until restore assigns one.
  final int? queueSequence;

  /// Fingerprint of the media playlist the segment store belongs to
  /// (INV-S10). Null until the first plan is resolved.
  final String? playlistHash;

  /// When a failed task's automatic retry becomes due (C1-08). Persisted so
  /// a process kill or queue pause during backoff no longer loses the
  /// pending retry; restore/resume re-evaluates it.
  final DateTime? retryAfter;

  /// Generation of the last admitted run. Diagnostics only.
  final int runGeneration;

  /// How many times this task was automatically re-queued by the repository
  /// after a failure (D-range: task-level auto-retry, max 3 attempts backed
  /// by [_maxAutoRetries]). Manual requeue/resume resets it.
  final int autoRetries;

  /// True when [outputPath] was adopted from an existing published file that
  /// belongs to a different task. Such a task must never delete that file.
  final bool borrowedOutput;

  final DateTime createdAt;
  final DateTime updatedAt;

  /// Content identity (INV-S7): one task per anime, episode and audio.
  /// Single source for the key format; presentation uses [buildDedupeKey].
  String get dedupeKey =>
      buildDedupeKey(animeSessionId, episodeNumber, audio, edition: edition);

  /// Canonical dedupe key format shared by repository and presentation.
  /// Edition participates only when present (P6.5 ARCH-05) so legacy keys
  /// are unchanged for the common case.
  static String buildDedupeKey(
    String animeSessionId,
    int episodeNumber,
    AudioVariant audio, {
    String? edition,
  }) =>
      '$animeSessionId:$episodeNumber:${audio.name}'
      '${(edition == null || edition.isEmpty) ? '' : ':$edition'}';

  /// Library identity (spec 6.5 amendment 2026-11-11): sanitized title +
  /// episode + audio + edition, independent of the rotating session ID.
  /// Single source shared by the repository dedupe and the presentation
  /// badge index (swarm C1-16 — the index previously keyed by session ID,
  /// losing the completed badge after session rotation).
  static String buildLibraryKey(
    String title,
    int episodeNumber,
    AudioVariant audio, {
    String? edition,
  }) {
    final titleKey = sanitizeForPath(title).toLowerCase();
    final editionKey = (edition == null || edition.isEmpty) ? '' : ':$edition';
    return '$titleKey:$episodeNumber:${audio.name}$editionKey';
  }

  double get progress {
    if (totalSegments <= 0) return 0;
    return completedSegments / totalSegments;
  }

  bool get isTerminal =>
      state == TaskState.completed ||
      state == TaskState.cancelled ||
      state == TaskState.failed;

  bool get isResumable =>
      state == TaskState.downloading ||
      state == TaskState.assembling ||
      state == TaskState.paused ||
      state == TaskState.queued ||
      state == TaskState.resolving;

  /// True while the task can still start or continue work on its own.
  bool get isRunnable =>
      state == TaskState.queued ||
      state == TaskState.resolving ||
      state == TaskState.downloading ||
      state == TaskState.assembling;

  DownloadTask copyWith({
    TaskState? state,
    int? totalSegments,
    int? completedSegments,
    int? failedSegments,
    Uri? outputPath,
    bool clearOutputPath = false,
    String? lastError,
    bool clearError = false,
    int? queueSequence,
    String? playlistHash,
    DateTime? retryAfter,
    bool clearRetryAfter = false,
    int? runGeneration,
    int? autoRetries,
    bool resetAutoRetries = false,
    bool? borrowedOutput,
    DateTime? updatedAt,
    String? animeSessionId,
    String? animeTitle,
    String? posterUrl,
    String? episodeSessionId,
    String? edition,
    bool clearEdition = false,
    Uri? playUrl,
    AudioVariant? audio,
  }) {
    return DownloadTask(
      taskId: taskId,
      animeSessionId: animeSessionId ?? this.animeSessionId,
      animeTitle: animeTitle ?? this.animeTitle,
      posterUrl: posterUrl ?? this.posterUrl,
      episodeNumber: episodeNumber,
      episodeSessionId: episodeSessionId ?? this.episodeSessionId,
      edition: clearEdition ? null : (edition ?? this.edition),
      playUrl: playUrl ?? this.playUrl,
      audio: audio ?? this.audio,
      qualityLabel: qualityLabel,
      state: state ?? this.state,
      totalSegments: totalSegments ?? this.totalSegments,
      completedSegments: completedSegments ?? this.completedSegments,
      failedSegments: failedSegments ?? this.failedSegments,
      outputPath: clearOutputPath ? null : (outputPath ?? this.outputPath),
      lastError: clearError ? null : (lastError ?? this.lastError),
      queueSequence: queueSequence ?? this.queueSequence,
      playlistHash: playlistHash ?? this.playlistHash,
      retryAfter: clearRetryAfter ? null : (retryAfter ?? this.retryAfter),
      runGeneration: runGeneration ?? this.runGeneration,
      autoRetries: autoRetries ?? (resetAutoRetries ? 0 : this.autoRetries),
      borrowedOutput: borrowedOutput ?? this.borrowedOutput,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'animeSessionId': animeSessionId,
    'animeTitle': animeTitle,
    'posterUrl': posterUrl,
    'episodeNumber': episodeNumber,
    'episodeSessionId': episodeSessionId,
    'edition': edition,
    'playUrl': playUrl.toString(),
    'audio': audio.name,
    'qualityLabel': qualityLabel,
    'state': state.name,
    'totalSegments': totalSegments,
    'completedSegments': completedSegments,
    'failedSegments': failedSegments,
    'outputPath': outputPath?.toString(),
    'lastError': lastError,
    'queueSequence': queueSequence,
    'playlistHash': playlistHash,
    'retryAfter': retryAfter?.toIso8601String(),
    'runGeneration': runGeneration,
    'autoRetries': autoRetries,
    'borrowedOutput': borrowedOutput,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };
}
