import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../domain/models/app_config.dart';
import '../storage/atomic_write.dart';

typedef ConfigDirectoryProvider = Future<Directory> Function();

class ConfigRepository {
  ConfigRepository({ConfigDirectoryProvider? directoryProvider, this.log})
    : _directoryProvider =
          directoryProvider ?? getApplicationDocumentsDirectory;

  final ConfigDirectoryProvider _directoryProvider;
  final void Function(String message)? log;

  static const String fileName = 'config.json';

  Future<File> configFile() async {
    final directory = await _directoryProvider();
    return File(p.join(directory.path, fileName));
  }

  Future<AppConfig> load() async {
    final file = await configFile();
    if (!await file.exists()) {
      log?.call('No config file found, using defaults');
      return const AppConfig();
    }

    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        log?.call('Config root was not a JSON object, using defaults');
        await _backupCorrupt(file);
        return const AppConfig();
      }

      final migrated = _migrate(decoded);
      return AppConfig.fromJson(
        migrated,
        onSubstitute: (message) => log?.call(message),
      );
    } catch (error) {
      log?.call('Config could not be parsed ($error), using defaults');
      // Quarantine before the next save erases the recoverable file (A4-09;
      // defaults-on-corrupt itself is FR-1.5-intended).
      await _backupCorrupt(file);
      return const AppConfig();
    }
  }

  Future<void> _backupCorrupt(File file) async {
    try {
      if (await file.exists()) {
        await file.copy('${file.path}.corrupt');
      }
    } catch (_) {
      // Best-effort backup.
    }
  }

  Map<String, dynamic> _migrate(Map<String, dynamic> json) {
    final rawVersion = json['schemaVersion'];
    final version = rawVersion is int ? rawVersion : 0;
    if (version > AppConfig.currentSchemaVersion) {
      log?.call(
        'Config schema $version is newer than supported '
        '${AppConfig.currentSchemaVersion}, reading known keys only',
      );
      return json;
    }
    if (version < AppConfig.currentSchemaVersion) {
      log?.call(
        'Migrating config schema $version to '
        '${AppConfig.currentSchemaVersion}',
      );
    }
    return json;
  }

  Future<void> save(AppConfig config) async {
    final file = await configFile();
    await atomicWrite(file, config.encode());
  }
}

class DebugLog {
  static void toConsole(String message) {
    if (kDebugMode) {
      debugPrint('ConfigRepository: $message');
    }
  }
}
