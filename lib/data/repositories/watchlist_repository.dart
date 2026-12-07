import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../domain/models/watchlist_entry.dart';
import '../storage/atomic_write.dart';

typedef WatchlistDirectoryProvider = Future<Directory> Function();

class WatchlistRepository {
  WatchlistRepository({WatchlistDirectoryProvider? directoryProvider, this.log})
    : _directoryProvider =
          directoryProvider ?? getApplicationDocumentsDirectory;

  final WatchlistDirectoryProvider _directoryProvider;
  final void Function(String message)? log;

  static const String fileName = 'watchlist.json';

  /// Serializes every write (swarm A4-01): load→transform→save mutations go
  /// through [update], so concurrent writers (toggle, completion history,
  /// auto-relink) can never interleave around a stale snapshot and lose
  /// each other's changes. Plain [save] is chained too.
  Future<void> _writeChain = Future<void>.value();

  Future<File> watchlistFile() async {
    final directory = await _directoryProvider();
    return File(p.join(directory.path, fileName));
  }

  static const int currentSchemaVersion = 2;

  /// Set while [update] performs its locked load, so the v1→v2 migration
  /// save inside [load] is skipped (the update's own write persists v2) —
  /// otherwise the migration save would chain onto the very write chain
  /// the update is holding and deadlock.
  bool _suppressMigrationSave = false;

  Future<List<WatchlistEntry>> load() async {
    final file = await watchlistFile();
    if (!await file.exists()) return const [];

    final (:entries, :isLegacy) = await _readEntries(file);
    // Port §5: migrate v1 to the v2 envelope atomically on first load, not
    // on the next mutation, so the on-disk schema is always current.
    if (isLegacy && !_suppressMigrationSave) await save(entries);
    return entries;
  }

  /// Load→transform→save as one serialized transaction. The transform runs
  /// against the freshest list, inside the write chain, so no concurrent
  /// mutation can be lost. Returns the persisted list.
  Future<List<WatchlistEntry>> update(
    List<WatchlistEntry> Function(List<WatchlistEntry> current) transform,
  ) {
    final run = _writeChain.then((_) async {
      _suppressMigrationSave = true;
      final List<WatchlistEntry> current;
      try {
        current = await load();
      } finally {
        _suppressMigrationSave = false;
      }
      final next = transform(current);
      await _saveLocked(next);
      return next;
    });
    _writeChain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _saveLocked(List<WatchlistEntry> entries) async {
    final file = await watchlistFile();
    await _writeEntries(file, entries);
  }

  Future<({List<WatchlistEntry> entries, bool isLegacy})> _readEntries(
    File file,
  ) async {
    if (!await file.exists()) {
      return (entries: const <WatchlistEntry>[], isLegacy: false);
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      // v1 was a bare array; v2 is an envelope with schemaVersion + entries.
      final isLegacy = decoded is List;
      final values = switch (decoded) {
        final List list => list,
        final Map<String, dynamic> envelope
            when envelope['schemaVersion'] == 2 &&
                envelope['entries'] is List =>
          envelope['entries'] as List,
        _ => null,
      };
      if (values == null) {
        // Unknown shape (incl. a NEWER schemaVersion): quarantine a copy
        // before any later save overwrites the recoverable file (A4-09).
        log?.call('Watchlist had an unknown shape, using empty list');
        await _backupCorrupt(file);
        return (entries: const <WatchlistEntry>[], isLegacy: false);
      }
      final entries = <WatchlistEntry>[];
      for (final value in values) {
        final entry = WatchlistEntry.fromJson(value);
        if (entry != null) entries.add(entry);
      }
      // Entries migrated from v1 keep title-based matching (their session
      // IDs may already be dead); v2 entries match by session (A4-05).
      if (isLegacy) {
        return (
          entries: [
            for (final entry in entries)
              entry.titleMatchFallback
                  ? entry
                  : entry.copyWith(titleMatchFallback: true),
          ],
          isLegacy: true,
        );
      }
      return (entries: entries, isLegacy: false);
    } catch (error) {
      log?.call('Watchlist could not be parsed ($error), using empty list');
      await _backupCorrupt(file);
      return (entries: const <WatchlistEntry>[], isLegacy: false);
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

  Future<void> save(List<WatchlistEntry> entries) {
    final run = _writeChain.then((_) => _saveLocked(entries));
    _writeChain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _writeEntries(File file, List<WatchlistEntry> entries) async {
    // atomicWrite (P6.5 ARCH-07): the fixed-name `.tmp` here was the N22
    // torn-write race — two overlapping toggles/relinks could interleave the
    // write and rename of the same temp file.
    final envelope = <String, dynamic>{
      'schemaVersion': currentSchemaVersion,
      'entries': entries.map((entry) => entry.toJson()).toList(),
    };
    await atomicWrite(file, jsonEncode(envelope));
  }
}
