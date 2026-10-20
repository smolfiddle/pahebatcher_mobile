import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../domain/models/download_task.dart';

/// Persists the task list (spec 8.5, tasks root `tasks.json`). Writes are
/// atomic so a process kill cannot leave half a JSON document behind.
class TaskRegistry {
  TaskRegistry({required Directory root}) : _file = File(p.join(root.path, 'tasks.json'));

  final File _file;

  Future<List<DownloadTask>> load() async {
    if (!await _file.exists()) return [];
    try {
      final raw = jsonDecode(await _file.readAsString());
      if (raw is! List) return [];
      return raw
          .whereType<Map>()
          .map((json) => DownloadTask.fromJson(json.cast<String, dynamic>()))
          .toList();
    } on FormatException {
      return [];
    } on TypeError {
      return [];
    }
  }

  Future<void> save(List<DownloadTask> tasks) async {
    await _file.parent.create(recursive: true);
    // Unique temp name: task transitions can persist concurrently.
    final temp = File('${_file.path}.${_tempToken()}.tmp');
    await temp.writeAsString(
      jsonEncode(tasks.map((task) => task.toJson()).toList()),
      flush: true,
    );
    await temp.rename(_file.path);
  }

  static String _tempToken() {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final salt = Random().nextInt(1 << 32).toRadixString(16);
    return '$stamp-$salt';
  }
}
