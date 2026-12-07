import 'dart:io';
import 'dart:math';

/// Single atomic file-write primitive (P6.5 ARCH-07): create the parent
/// directory, write a uniquely named temp file, flush to disk, then rename.
/// Previously re-implemented four times with three temp-token schemes; the
/// watchlist copy still used a fixed `.tmp` name — the exact torn-write race
/// audit N22 fixed for config.
Future<void> atomicWrite(
  File target,
  String payload, {
  Future<void> Function()? beforeRename,
}) async {
  await target.parent.create(recursive: true);
  final token =
      '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32).toRadixString(16)}';
  final temp = File('${target.path}.$token.tmp');
  try {
    await temp.writeAsString(payload, flush: true);
    await beforeRename?.call();
    await temp.rename(target.path);
  } catch (_) {
    // Never leak the temp file on a failed write/rename (swarm C1-20).
    try {
      if (await temp.exists()) await temp.delete();
    } catch (_) {
      // Best-effort cleanup.
    }
    rethrow;
  }
}
