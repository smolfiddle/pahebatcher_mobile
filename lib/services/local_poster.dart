import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/title_key.dart';

/// Resolves a series poster from the copy already stored beside its episodes,
/// so tiles never re-fetch an image that is on the device (2026-12-01).
/// Library roots are supplied by the caller (they depend on the configured
/// outputDir); the app-specific external dir is a fallback for legacy files.
class LocalPosterResolver {
  LocalPosterResolver({this.libraryRoots = const <Directory>[]});

  final List<Directory> libraryRoots;

  List<Directory>? _fallbackRoots;

  /// Mirrors the repository's folder sanitizer (swarm A4-04): one shared
  /// `sanitizeForPath` contract so poster lookup always hits the folder the
  /// writer created, for long and odd titles alike.
  static String sanitize(String title) => sanitizeForPath(title);

  /// Magic-byte check (JPEG/PNG/GIF/WebP): an HTML error body saved as
  /// poster.jpg must never outrank the network poster (swarm A4-06).
  static bool looksLikeImage(Uint8List bytes) {
    if (bytes.length < 12) return false;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
    if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E) return true;
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return true;
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// Fallback roots are resolved once and cached (swarm A4-12): previously
  /// every poster tile paid two platform-channel directory lookups.
  Future<List<Directory>> _fallbacks() async {
    final cached = _fallbackRoots;
    if (cached != null) return cached;
    final roots = <Directory>[];
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) {
        roots.add(Directory(p.join(external.path, 'pahebatcher')));
      }
      final support = await getApplicationSupportDirectory();
      roots.add(Directory(p.join(support.path, 'pahebatcher')));
    } catch (_) {
      // Storage unavailable (e.g. no plugin in tests); network still works.
    }
    _fallbackRoots = roots;
    return roots;
  }

  Future<Uint8List?> read(String title) async {
    final folder = sanitize(title);
    final candidates = <String>[
      for (final root in libraryRoots) p.join(root.path, folder, 'poster.jpg'),
      for (final root in await _fallbacks())
        p.join(root.path, folder, 'poster.jpg'),
    ];
    for (final path in candidates) {
      try {
        final file = File(path);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (looksLikeImage(bytes)) return bytes;
        }
      } on FileSystemException {
        // Try the next candidate.
      }
    }
    return null;
  }
}
