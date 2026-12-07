import '../title_key.dart';
import 'anime.dart';
import 'app_config.dart';

/// Per-entry settings for the foreground watchlist check (port spec D7).
/// V1 persists these but inherits them from AppConfig when enqueueing.
class WatchlistCheckSettings {
  const WatchlistCheckSettings({
    this.autoDownload = false,
    this.quality = VideoQuality.p1080,
    this.audio = AudioVariant.sub,
    this.maxParallel = 2,
    this.hlsWorkers = 8,
    this.keepTemp = false,
    this.autoRetry = true,
  });

  factory WatchlistCheckSettings.fromConfig(AppConfig config) {
    return WatchlistCheckSettings(
      autoDownload: false,
      quality: config.quality,
      audio: config.audio,
      maxParallel: config.maxParallel,
      hlsWorkers: config.hlsWorkers,
      keepTemp: config.keepTemp,
      autoRetry: config.autoRetry,
    );
  }

  final bool autoDownload;
  final VideoQuality quality;
  final AudioVariant audio;
  final int maxParallel;
  final int hlsWorkers;
  final bool keepTemp;
  final bool autoRetry;

  Map<String, dynamic> toJson() => {
    'autoDownload': autoDownload,
    'quality': quality.label,
    'audio': audio.label,
    'maxParallel': maxParallel,
    'hlsWorkers': hlsWorkers,
    'keepTemp': keepTemp,
    'autoRetry': autoRetry,
  };

  static WatchlistCheckSettings fromJson(Object? value) {
    if (value is! Map<String, dynamic>) {
      return const WatchlistCheckSettings();
    }
    return WatchlistCheckSettings(
      autoDownload: value['autoDownload'] == true,
      quality: VideoQuality.fromLabel(value['quality']) ?? VideoQuality.p1080,
      audio: AudioVariant.fromLabel(value['audio']) ?? AudioVariant.sub,
      maxParallel: (value['maxParallel'] as num?)?.toInt() ?? 2,
      hlsWorkers: (value['hlsWorkers'] as num?)?.toInt() ?? 8,
      keepTemp: value['keepTemp'] == true,
      autoRetry: value['autoRetry'] != false,
    );
  }

  WatchlistCheckSettings copyWith({bool? autoDownload}) {
    return WatchlistCheckSettings(
      autoDownload: autoDownload ?? this.autoDownload,
      quality: quality,
      audio: audio,
      maxParallel: maxParallel,
      hlsWorkers: hlsWorkers,
      keepTemp: keepTemp,
      autoRetry: autoRetry,
    );
  }
}

class WatchlistEntry {
  const WatchlistEntry({
    required this.anime,
    required this.addedAt,
    this.check = const WatchlistCheckSettings(),
    this.lastCheckedAt,
    this.downloadedEpisodeNumbers = const <int>{},
    this.pendingEpisodeNumbers = const <int>{},
    this.titleMatchFallback = false,
  });

  final Anime anime;
  final DateTime addedAt;

  /// Per-entry check settings and history (port spec §5).
  final WatchlistCheckSettings check;
  final DateTime? lastCheckedAt;
  final Set<int> downloadedEpisodeNumbers;

  /// Episodes queued by a watchlist check whose completion has not yet been
  /// recorded into [downloadedEpisodeNumbers] (swarm A4-15). Persisted at
  /// enqueue time so a process kill (or the 4 h completion-listener window)
  /// cannot lose the sticky-history intent; reconciled at the next check.
  final Set<int> pendingEpisodeNumbers;

  /// True only for entries migrated from the v1 bare-array schema, whose
  /// session IDs may already be dead (swarm A4-05). Enables the title-only
  /// fallback in [matches]; v2 entries match by session ID only, so two
  /// distinct same-title series never collide.
  final bool titleMatchFallback;

  String get titleKey => normalizeTitleKey(anime.title);

  bool matches(Anime other) {
    if (anime.sessionId == other.sessionId) return true;
    return titleMatchFallback && titleKey == normalizeTitleKey(other.title);
  }

  WatchlistEntry copyWith({
    Anime? anime,
    WatchlistCheckSettings? check,
    DateTime? lastCheckedAt,
    Set<int>? downloadedEpisodeNumbers,
    Set<int>? pendingEpisodeNumbers,
    bool? titleMatchFallback,
  }) {
    return WatchlistEntry(
      anime: anime ?? this.anime,
      addedAt: addedAt,
      check: check ?? this.check,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      downloadedEpisodeNumbers:
          downloadedEpisodeNumbers ?? this.downloadedEpisodeNumbers,
      pendingEpisodeNumbers:
          pendingEpisodeNumbers ?? this.pendingEpisodeNumbers,
      titleMatchFallback: titleMatchFallback ?? this.titleMatchFallback,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'sessionId': anime.sessionId,
      'title': anime.title,
      'pageUrl': anime.pageUrl.toString(),
      'posterUrl': anime.posterUrl,
      'year': anime.year,
      'type': anime.type,
      'episodeCount': anime.episodeCount,
      'addedAt': addedAt.toIso8601String(),
      'check': check.toJson(),
      'lastCheckedAt': lastCheckedAt?.toIso8601String(),
      'downloaded': downloadedEpisodeNumbers.toList()..sort(),
      'pending': pendingEpisodeNumbers.toList()..sort(),
      'legacyTitleMatch': titleMatchFallback,
    };
  }

  static WatchlistEntry? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final sessionId = value['sessionId'];
    final title = value['title'];
    final pageUrl = value['pageUrl'];
    if (sessionId is! String || title is! String || pageUrl is! String) {
      return null;
    }
    final uri = Uri.tryParse(pageUrl);
    if (uri == null) return null;
    final addedAt = DateTime.tryParse('${value['addedAt']}') ?? DateTime.now();
    final rawDownloaded = value['downloaded'];
    final downloaded = <int>{};
    if (rawDownloaded is List) {
      for (final number in rawDownloaded) {
        if (number is int) downloaded.add(number);
      }
    }
    final rawPending = value['pending'];
    final pending = <int>{};
    if (rawPending is List) {
      for (final number in rawPending) {
        if (number is int) pending.add(number);
      }
    }
    return WatchlistEntry(
      anime: Anime(
        sessionId: sessionId,
        title: title,
        pageUrl: uri,
        posterUrl: value['posterUrl'] is String
            ? value['posterUrl'] as String
            : null,
        year: value['year'] is int ? value['year'] as int : null,
        type: value['type'] is String ? value['type'] as String : null,
        episodeCount: value['episodeCount'] is int
            ? value['episodeCount'] as int
            : null,
      ),
      addedAt: addedAt,
      check: WatchlistCheckSettings.fromJson(value['check']),
      lastCheckedAt: value['lastCheckedAt'] is String
          ? DateTime.tryParse(value['lastCheckedAt'] as String)
          : null,
      downloadedEpisodeNumbers: downloaded,
      pendingEpisodeNumbers: pending,
      titleMatchFallback: value['legacyTitleMatch'] == true,
    );
  }
}
