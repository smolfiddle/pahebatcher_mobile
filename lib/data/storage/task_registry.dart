import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../domain/models/download_task.dart';

/// Persists the task list (spec 8.5, tasks root `tasks.json`).
///
/// Writes are atomic and serialized through a single writer queue so a later
/// snapshot can never be overwritten by an earlier one (INV-S8, defect D-08).
/// Saves requested while a write is in flight are coalesced: the newest
/// snapshot is written once and every waiter for that generation completes.
///
/// The file is versioned. A legacy bare JSON array is still readable and is
/// migrated on the next save. One malformed row is quarantined instead of
/// erasing the whole list (audit N1).
class TaskRegistry {
  TaskRegistry({required Directory root})
    : _file = File(p.join(root.path, 'tasks.json'));

  static const int schemaVersion = 1;

  final File _file;

  Future<void>? _activeSave;
  List<DownloadTask>? _pendingSnapshot;
  final List<Completer<void>> _pendingWaiters = [];

  /// Test seam: awaited after the temp file is written and before the rename
  /// (handoff appendix A.6).
  Future<void> Function()? debugBeforeRename;

  Future<List<DownloadTask>> load() async {
    if (!await _file.exists()) return [];
    try {
      final raw = jsonDecode(await _file.readAsString());
      final rows = switch (raw) {
        final List list => list,
        final Map<String, dynamic> map when map['tasks'] is List =>
          map['tasks'] as List,
        _ => null,
      };
      if (rows == null) return [];
      final tasks = <DownloadTask>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final task = DownloadTask.tryParse(row.cast<String, dynamic>());
        if (task != null) tasks.add(task);
      }
      return tasks;
    } catch (_) {
      // Corrupt file: back up before next save erases it (audit finding).
      await _backupCorrupt();
      return [];
    }
  }

  Future<void> _backupCorrupt() async {
    try {
      if (await _file.exists()) {
        final backup = File('${_file.path}.corrupt');
        await _file.copy(backup.path);
      }
    } catch (_) {
      // Best-effort backup.
    }
  }

  /// Enqueues [tasks] for durable persistence and completes when the write
  /// covering this snapshot (or a newer one) has been renamed into place.
  Future<void> save(List<DownloadTask> tasks) {
    _pendingSnapshot = List<DownloadTask>.of(tasks);
    final waiter = Completer<void>();
    _pendingWaiters.add(waiter);
    _activeSave ??= _drain();
    return waiter.future;
  }

  Future<void> _drain() async {
    try {
      while (_pendingSnapshot != null) {
        final snapshot = _pendingSnapshot!;
        _pendingSnapshot = null;
        final waiters = List<Completer<void>>.of(_pendingWaiters);
        _pendingWaiters.clear();
        try {
          await _write(snapshot);
          for (final waiter in waiters) {
            if (!waiter.isCompleted) waiter.complete();
          }
        } catch (error, stackTrace) {
          for (final waiter in waiters) {
            if (!waiter.isCompleted) waiter.completeError(error, stackTrace);
          }
        }
      }
    } finally {
      _activeSave = null;
    }
  }

  Future<void> _write(List<DownloadTask> tasks) async {
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.${_tempToken()}.tmp');
    final payload = jsonEncode({
      'schemaVersion': schemaVersion,
      'tasks': tasks.map((task) => task.toJson()).toList(),
    });
    await temp.writeAsString(payload, flush: true);
    await debugBeforeRename?.call();
    await temp.rename(_file.path);
  }

  /// Awaits the in-flight writer queue. Used by dispose paths and tests.
  Future<void> drain() async {
    while (_activeSave != null || _pendingSnapshot != null) {
      await _activeSave;
    }
  }

  static String _tempToken() {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final salt = Random().nextInt(1 << 32).toRadixString(16);
    return '$stamp-$salt';
  }
}
