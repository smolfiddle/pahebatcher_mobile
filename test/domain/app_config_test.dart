import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/app_config.dart';

void main() {
  test('defaults match the specification', () {
    const config = AppConfig();
    expect(config.quality, VideoQuality.p1080);
    expect(config.audio, AudioVariant.sub);
    expect(config.maxParallel, 2);
    expect(config.hlsWorkers, 8);
    expect(config.resolveAhead, 3);
    expect(config.cacheTtl, const Duration(minutes: 15));
    expect(config.clearanceTtl, const Duration(hours: 24));
    expect(config.autoRetry, isTrue);
    expect(config.keepTemp, isFalse);
    expect(config.onboardingSeen, isFalse);
  });

  test('fromJson falls back and reports substitutions', () {
    final substitutions = <String>[];
    final config = AppConfig.fromJson(
      {
        'quality': '4k',
        'audio': 'nope',
        'maxParallel': 99,
        'hlsWorkers': 'many',
        'resolveAhead': -1,
        'keepTemp': 'yes',
        'cacheTtlMinutes': 0,
        'onboardingSeen': 1,
      },
      onSubstitute: substitutions.add,
    );

    expect(config.quality, VideoQuality.p1080);
    expect(config.audio, AudioVariant.sub);
    expect(config.maxParallel, 2);
    expect(config.hlsWorkers, 8);
    expect(config.resolveAhead, 3);
    expect(config.keepTemp, isFalse);
    expect(config.cacheTtlMinutes, 15);
    expect(config.onboardingSeen, isFalse);
    expect(substitutions, hasLength(8));
  });

  test('missing keys keep defaults without substitutions', () {
    final substitutions = <String>[];
    final config = AppConfig.fromJson({}, onSubstitute: substitutions.add);
    expect(config.maxParallel, 2);
    expect(substitutions, isEmpty);
  });

  test('encode and decode roundtrip preserves values', () {
    final original = const AppConfig().copyWith(
      quality: VideoQuality.p720,
      audio: AudioVariant.dub,
      maxParallel: 4,
      keepTemp: true,
      onboardingSeen: true,
      manualCookie: 'cookie-value',
      manualUserAgent: 'agent',
    );

    final decoded = AppConfig.fromJson(
      jsonDecode(original.encode()) as Map<String, dynamic>,
    );

    expect(decoded.quality, VideoQuality.p720);
    expect(decoded.audio, AudioVariant.dub);
    expect(decoded.maxParallel, 4);
    expect(decoded.keepTemp, isTrue);
    expect(decoded.onboardingSeen, isTrue);
    expect(decoded.manualCookie, 'cookie-value');
    expect(decoded.manualUserAgent, 'agent');
    expect(decoded.schemaVersion, AppConfig.currentSchemaVersion);
  });

  test('empty manual clearance strings become null', () {
    final config = AppConfig.fromJson({
      'manualCookie': '',
      'manualUserAgent': '   ',
    });
    expect(config.manualCookie, isNull);
    expect(config.manualUserAgent, isNull);
  });
}
