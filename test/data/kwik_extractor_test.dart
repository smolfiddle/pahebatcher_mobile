import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/scraping/kwik_extractor.dart';
import 'package:pahebatcher/domain/errors.dart';

void main() {
  const packer = JsPacker();

  group('JsPacker', () {
    test('unpacks a classic p.a.c.k.e.r payload', () {
      const packed =
          "eval(function(p,a,c,k,e,d){return p}('1 0 2.3(\"4\")',10,5,"
          "'write|document|the|of|hello'.split('|'),0,{}))";
      final unpacked = packer.unpack(packed);
      expect(unpacked, contains('document'));
      expect(unpacked, contains('hello'));
      expect(unpacked, isNot(contains("'write|document")));
    });

    test('leaves unpacked text untouched', () {
      const source = 'var x = 1; console.log(x);';
      expect(packer.unpack(source), source);
    });
  });

  group('KwikExtractor.extractM3u8', () {
    final extractor = KwikExtractor();

    test('finds a direct m3u8 URL', () {
      const html =
          '<script>var src = "https://cdn.kwik.si/e/abc/source.uwu.m3u8";'
          '</script>';
      expect(
        extractor.extractM3u8(html),
        'https://cdn.kwik.si/e/abc/source.uwu.m3u8',
      );
    });

    test('unwraps an escaped eval string', () {
      const html =
          "<script>eval(\"var s='https:\\/\\/cdn.kwik.si\\/e1.uwu.m3u8';\");"
          '</script>';
      expect(
        extractor.extractM3u8(html),
        'https://cdn.kwik.si/e1.uwu.m3u8',
      );
    });

    test('falls back to a source tag', () {
      const html =
          '<video><source src="https://cdn.kwik.si/e2/playlist.m3u8" '
          'type="application/vnd.apple.mpegurl"></video>';
      expect(
        extractor.extractM3u8(html),
        'https://cdn.kwik.si/e2/playlist.m3u8',
      );
    });

    test('returns null when nothing is found', () {
      expect(extractor.extractM3u8('<html>nope</html>'), isNull);
    });

    test('ensureExtractable throws ExtractionException', () {
      expect(
        () => extractor.ensureExtractable('<html>nope</html>'),
        throwsA(isA<ExtractionException>()),
      );
    });
  });
}
