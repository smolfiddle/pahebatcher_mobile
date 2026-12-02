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

  Future<File> watchlistFile() async {
    final directory = await _directoryProvider();
    return File(p.join(directory.path, fileName));
  }

  static const int currentSchemaVersion = 2;

  Future<List<WatchlistEntry>> load() async {
    final file = await watchlistFile();
    if (!await file.exists()) return const [];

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
        log?.call('Watchlist had an unknown shape, using empty list');
        return const [];
      }
      final entries = <WatchlistEntry>[];
      for (final value in values) {
        final entry = WatchlistEntry.fromJson(value);
        if (entry != null) entries.add(entry);
      }
      // Port §5: migrate v1 to the v2 envelope atomically on first load, not
      // on the next mutation, so the on-disk schema is always current.
      if (isLegacy) await save(entries);
      return entries;
    } catch (error) {
      log?.call('Watchlist could not be parsed ($error), using empty list');
      return const [];
    }
  }

  Future<void> save(List<WatchlistEntry> entries) async {
    final file = await watchlistFile();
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
