import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/title_key.dart';
import 'package:pahebatcher/services/local_poster.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local_poster');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<File> writePoster(String folder, List<int> bytes) async {
    final dir = Directory('${root.path}/$folder')..createSync(recursive: true);
    final file = File('${dir.path}/poster.jpg');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  test('sanitize matches the shared library sanitizer (A4-04/06)', () {
    const title = 'Dr. Stone: New World!!  (2023)';
    expect(LocalPosterResolver.sanitize(title), sanitizeForPath(title));
    expect(
      LocalPosterResolver.sanitize('x' * 200).length,
      sanitizeForPath('x' * 200).length,
    );
  });

  test('HTML error body named poster.jpg is not preferred', () async {
    await writePoster(
      LocalPosterResolver.sanitize('Naruto'),
      '<html>Access Denied</html>'.codeUnits,
    );
    final resolver = LocalPosterResolver(libraryRoots: [root]);
    expect(await resolver.read('Naruto'), isNull);
  });

  test('real JPEG bytes are returned', () async {
    final jpeg = Uint8List.fromList([
      0xFF,
      0xD8,
      0xFF,
      0xE0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0xFF,
      0xD9,
    ]);
    await writePoster(LocalPosterResolver.sanitize('Naruto'), jpeg);
    final resolver = LocalPosterResolver(libraryRoots: [root]);
    expect(await resolver.read('Naruto'), jpeg);
  });
}
