import 'dart:convert';

enum AudioVariant {
  sub('sub'),
  dub('dub'),
  hardsub('hardsub');

  const AudioVariant(this.label);

  final String label;

  static AudioVariant? fromLabel(Object? value) {
    if (value is! String) return null;
    for (final variant in AudioVariant.values) {
      if (variant.label == value) return variant;
    }
    return null;
  }
}

enum VideoQuality {
  p360('360p'),
  p480('480p'),
  p720('720p'),
  p1080('1080p');

  const VideoQuality(this.label);

  final String label;

  static VideoQuality? fromLabel(Object? value) {
    if (value is! String) return null;
    for (final quality in VideoQuality.values) {
      if (quality.label == value) return quality;
    }
    return null;
  }
}

class AppConfig {
  const AppConfig({
    this.schemaVersion = currentSchemaVersion,
    this.quality = VideoQuality.p1080,
    this.audio = AudioVariant.sub,
    this.maxParallel = 2,
    this.hlsWorkers = 8,
    this.outputDir = '',
    this.keepTemp = false,
    this.resolveAhead = 3,
    this.cacheTtlMinutes = 15,
    this.autoRetry = true,
    this.clearanceTtlHours = 24,
    this.manualCookie,
    this.manualUserAgent,
    this.onboardingSeen = false,
  });

  static const int currentSchemaVersion = 1;

  static const int maxParallelCeiling = 8;
  static const int hlsWorkersCeiling = 16;
  static const int resolveAheadCeiling = 10;
  static const int cacheTtlMinutesCeiling = 1440;
  static const int clearanceTtlHoursCeiling = 168;

  final int schemaVersion;
  final VideoQuality quality;
  final AudioVariant audio;
  final int maxParallel;
  final int hlsWorkers;
  final String outputDir;
  final bool keepTemp;
  final int resolveAhead;
  final int cacheTtlMinutes;
  final bool autoRetry;
  final int clearanceTtlHours;
  final String? manualCookie;
  final String? manualUserAgent;
  final bool onboardingSeen;

  Duration get cacheTtl => Duration(minutes: cacheTtlMinutes);
  Duration get clearanceTtl => Duration(hours: clearanceTtlHours);

  AppConfig copyWith({
    int? schemaVersion,
    VideoQuality? quality,
    AudioVariant? audio,
    int? maxParallel,
    int? hlsWorkers,
    String? outputDir,
    bool? keepTemp,
    int? resolveAhead,
    int? cacheTtlMinutes,
    bool? autoRetry,
    int? clearanceTtlHours,
    String? manualCookie,
    String? manualUserAgent,
    bool? onboardingSeen,
    bool clearManualClearance = false,
  }) {
    return AppConfig(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      quality: quality ?? this.quality,
      audio: audio ?? this.audio,
      maxParallel: maxParallel ?? this.maxParallel,
      hlsWorkers: hlsWorkers ?? this.hlsWorkers,
      outputDir: outputDir ?? this.outputDir,
      keepTemp: keepTemp ?? this.keepTemp,
      resolveAhead: resolveAhead ?? this.resolveAhead,
      cacheTtlMinutes: cacheTtlMinutes ?? this.cacheTtlMinutes,
      autoRetry: autoRetry ?? this.autoRetry,
      clearanceTtlHours: clearanceTtlHours ?? this.clearanceTtlHours,
      manualCookie: clearManualClearance
          ? null
          : (manualCookie ?? this.manualCookie),
      manualUserAgent: clearManualClearance
          ? null
          : (manualUserAgent ?? this.manualUserAgent),
      onboardingSeen: onboardingSeen ?? this.onboardingSeen,
    );
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'quality': quality.label,
    'audio': audio.label,
    'maxParallel': maxParallel,
    'hlsWorkers': hlsWorkers,
    'outputDir': outputDir,
    'keepTemp': keepTemp,
    'resolveAhead': resolveAhead,
    'cacheTtlMinutes': cacheTtlMinutes,
    'autoRetry': autoRetry,
    'clearanceTtlHours': clearanceTtlHours,
    'manualCookie': manualCookie,
    'manualUserAgent': manualUserAgent,
    'onboardingSeen': onboardingSeen,
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static AppConfig fromJson(
    Map<String, dynamic> json, {
    void Function(String message)? onSubstitute,
  }) {
    void substitute(String key, Object? invalid, Object? fallback) {
      onSubstitute?.call(
        'config key "$key" had invalid value "$invalid", using "$fallback"',
      );
    }

    final defaults = const AppConfig();

    final quality = VideoQuality.fromLabel(json['quality']);
    if (quality == null && json.containsKey('quality')) {
      substitute('quality', json['quality'], defaults.quality.label);
    }

    final audio = AudioVariant.fromLabel(json['audio']);
    if (audio == null && json.containsKey('audio')) {
      substitute('audio', json['audio'], defaults.audio.label);
    }

    int readInt(String key, int fallback, int min, int max) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is int && value >= min && value <= max) return value;
      substitute(key, value, fallback);
      return fallback;
    }

    bool readBool(String key, bool fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is bool) return value;
      substitute(key, value, fallback);
      return fallback;
    }

    String? readNullableString(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is String && value.trim().isNotEmpty) return value;
      substitute(key, value, null);
      return null;
    }

    final rawOutputDir = json['outputDir'];
    if (rawOutputDir != null && rawOutputDir is! String) {
      substitute('outputDir', rawOutputDir, '');
    }

    return AppConfig(
      schemaVersion: currentSchemaVersion,
      quality: quality ?? defaults.quality,
      audio: audio ?? defaults.audio,
      maxParallel: readInt('maxParallel', defaults.maxParallel, 1, maxParallelCeiling),
      hlsWorkers: readInt('hlsWorkers', defaults.hlsWorkers, 1, hlsWorkersCeiling),
      outputDir: rawOutputDir is String ? rawOutputDir : '',
      keepTemp: readBool('keepTemp', defaults.keepTemp),
      resolveAhead: readInt('resolveAhead', defaults.resolveAhead, 0, resolveAheadCeiling),
      cacheTtlMinutes: readInt(
        'cacheTtlMinutes',
        defaults.cacheTtlMinutes,
        1,
        cacheTtlMinutesCeiling,
      ),
      autoRetry: readBool('autoRetry', defaults.autoRetry),
      clearanceTtlHours: readInt(
        'clearanceTtlHours',
        defaults.clearanceTtlHours,
        1,
        clearanceTtlHoursCeiling,
      ),
      manualCookie: readNullableString('manualCookie'),
      manualUserAgent: readNullableString('manualUserAgent'),
      onboardingSeen: readBool('onboardingSeen', defaults.onboardingSeen),
    );
  }
}
