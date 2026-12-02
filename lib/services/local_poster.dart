import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolves a series poster from the copy already stored beside its episodes,
/// so tiles never re-fetch an image that is on the device (2026-12-01).
/// Library roots are supplied by the caller (they depend on the configured
/// outputDir); the app-specific external dir is a fallback for legacy files.
class LocalPosterResolver {
  const LocalPosterResolver({this.libraryRoots = const <Directory>[]});

  final List<Directory> libraryRoots;

  /// Mirrors DownloadRepository._sanitize so folder names agree.
  static String sanitize(String title) {
    final cleaned = title.replaceAll(RegExp(r'[^\w\s.-]'), '').trim();
    final shortened = cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
    return shortened.isEmpty ? 'Unknown' : shortened;
  }

  Future<Uint8List?> read(String title) async {
    final folder = sanitize(title);
    final candidates = <String>[
      for (final root in libraryRoots)
        p.join(root.path, folder, 'poster.jpg'),
    ];
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) {
        candidates.add(p.join(external.path, 'pahebatcher', folder, 'poster.jpg'));
      }
      final support = await getApplicationSupportDirectory();
      candidates.add(p.join(support.path, 'pahebatcher', folder, 'poster.jpg'));
    } on FileSystemException {
      // Storage unavailable; the network fallback still applies.
    }
    for (final path in candidates) {
      try {
        final file = File(path);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (bytes.length > 12) return bytes;
        }
      } on FileSystemException {
        // Try the next candidate.
      }
    }
    return null;
  }
}
