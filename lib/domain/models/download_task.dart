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

  factory SegmentRecord.fromJson(Map<String, dynamic> json) {
    return SegmentRecord(
      index: json['index'] as int,
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      sha256: json['sha256'] as String? ?? '',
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
    this.posterUrl,
    this.totalSegments = 0,
    this.completedSegments = 0,
    this.failedSegments = 0,
    this.outputPath,
    this.lastError,
  });

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    return DownloadTask(
      taskId: json['taskId'] as String,
      animeSessionId: json['animeSessionId'] as String? ?? '',
      animeTitle: json['animeTitle'] as String? ?? '',
      posterUrl: json['posterUrl'] as String?,
      episodeNumber: (json['episodeNumber'] as num?)?.toInt() ?? 0,
      episodeSessionId: json['episodeSessionId'] as String? ?? '',
      playUrl: Uri.parse(json['playUrl'] as String? ?? 'https://animepahe.pw/'),
      audio: AudioVariant.values.firstWhere(
        (value) => value.name == json['audio'],
        orElse: () => AudioVariant.sub,
      ),
      qualityLabel: json['qualityLabel'] as String? ?? '1080p',
      state: TaskState.values.firstWhere(
        (value) => value.name == json['state'],
        orElse: () => TaskState.queued,
      ),
      totalSegments: (json['totalSegments'] as num?)?.toInt() ?? 0,
      completedSegments: (json['completedSegments'] as num?)?.toInt() ?? 0,
      failedSegments: (json['failedSegments'] as num?)?.toInt() ?? 0,
      outputPath: json['outputPath'] == null
          ? null
          : Uri.parse(json['outputPath'] as String),
      lastError: json['lastError'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  final String taskId;
  final String animeSessionId;
  final String animeTitle;
  final String? posterUrl;
  final int episodeNumber;
  final String episodeSessionId;
  final Uri playUrl;
  final AudioVariant audio;
  final String qualityLabel;
  final TaskState state;
  final int totalSegments;
  final int completedSegments;
  final int failedSegments;
  final Uri? outputPath;
  final String? lastError;
  final DateTime createdAt;
  final DateTime updatedAt;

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

  DownloadTask copyWith({
    TaskState? state,
    int? totalSegments,
    int? completedSegments,
    int? failedSegments,
    Uri? outputPath,
    String? lastError,
    bool clearError = false,
    DateTime? updatedAt,
  }) {
    return DownloadTask(
      taskId: taskId,
      animeSessionId: animeSessionId,
      animeTitle: animeTitle,
      posterUrl: posterUrl,
      episodeNumber: episodeNumber,
      episodeSessionId: episodeSessionId,
      playUrl: playUrl,
      audio: audio,
      qualityLabel: qualityLabel,
      state: state ?? this.state,
      totalSegments: totalSegments ?? this.totalSegments,
      completedSegments: completedSegments ?? this.completedSegments,
      failedSegments: failedSegments ?? this.failedSegments,
      outputPath: outputPath ?? this.outputPath,
      lastError: clearError ? null : (lastError ?? this.lastError),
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
    'playUrl': playUrl.toString(),
    'audio': audio.name,
    'qualityLabel': qualityLabel,
    'state': state.name,
    'totalSegments': totalSegments,
    'completedSegments': completedSegments,
    'failedSegments': failedSegments,
    'outputPath': outputPath?.toString(),
    'lastError': lastError,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };
}
