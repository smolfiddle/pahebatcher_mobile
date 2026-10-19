import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/config_repository.dart';
import 'package:pahebatcher/domain/models/app_config.dart';

void main() {
  late Directory root;
  late ConfigRepository repository;
  late List<String> logs;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('config_repository');
    logs = [];
    repository = ConfigRepository(
      directoryProvider: () async => root,
      log: logs.add,
    );
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('missing file yields defaults', () async {
    final config = await repository.load();
    expect(config.maxParallel, 2);
    expect(config.onboardingSeen, isFalse);
  });

  test('save then load roundtrips values', () async {
    final config = const AppConfig().copyWith(
      maxParallel: 5,
      quality: VideoQuality.p480,
      onboardingSeen: true,
    );
    await repository.save(config);

    final file = await repository.configFile();
    expect(await file.exists(), isTrue);

    final loaded = await repository.load();
    expect(loaded.maxParallel, 5);
    expect(loaded.quality, VideoQuality.p480);
    expect(loaded.onboardingSeen, isTrue);
  });

  test('save leaves no temporary file behind', () async {
    await repository.save(const AppConfig());
    final entries = root.listSync().map((entity) => entity.path).toList();
    expect(entries.where((path) => path.endsWith('.tmp')), isEmpty);
  });

  test('corrupt file yields defaults and logs', () async {
    final file = await repository.configFile();
    await file.writeAsString('{not json');
    final config = await repository.load();
    expect(config.maxParallel, 2);
    expect(logs, isNotEmpty);
  });

  test('invalid keys are substituted and logged', () async {
    final file = await repository.configFile();
    await file.writeAsString(
      jsonEncode({'maxParallel': 100, 'quality': '8k'}),
    );
    final config = await repository.load();
    expect(config.maxParallel, 2);
    expect(config.quality, VideoQuality.p1080);
    expect(logs.where((line) => line.contains('maxParallel')), isNotEmpty);
  });

  test('newer schema version is tolerated', () async {
    final file = await repository.configFile();
    await file.writeAsString(
      jsonEncode({'schemaVersion': 99, 'maxParallel': 3}),
    );
    final config = await repository.load();
    expect(config.maxParallel, 3);
    expect(logs.where((line) => line.contains('newer')), isNotEmpty);
  });
}
