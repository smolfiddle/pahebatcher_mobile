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

  Future<List<WatchlistEntry>> load() async {
    final file = await watchlistFile();
    if (!await file.exists()) return const [];

    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) {
        log?.call('Watchlist root was not a JSON array, using empty list');
        return const [];
      }
      final entries = <WatchlistEntry>[];
      for (final value in decoded) {
        final entry = WatchlistEntry.fromJson(value);
        if (entry != null) entries.add(entry);
      }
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
    await atomicWrite(file, jsonEncode(entries.map((entry) => entry.toJson()).toList()));
  }
}
