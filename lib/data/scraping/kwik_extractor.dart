import 'dart:convert';

import '../../domain/errors.dart';

class JsPacker {
  const JsPacker();

  static final RegExp _pattern = RegExp(
    r"\}\s*\(\s*'(.*)'\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*'(.*?)'\.split\('\|'\)",
    dotAll: true,
  );

  static const String digits =
      '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

  String unpack(String packed) {
    final match = _pattern.firstMatch(packed);
    if (match == null) return packed;

    final payload = match.group(1)!;
    final base = int.parse(match.group(2)!);
    final count = int.parse(match.group(3)!);
    final mapping = match.group(4)!.split('|');

    String encode(int value) {
      if (value < base) return digits[value];
      return encode(value ~/ base) + digits[value % base];
    }

    final lookup = <String, String>{};
    for (var i = 0; i < count; i++) {
      final key = encode(i);
      final replacement = i < mapping.length && mapping[i].isNotEmpty
          ? mapping[i]
          : key;
      lookup[key] = replacement;
    }

    return payload.replaceAllMapped(
      RegExp(r'\b\w+\b'),
      (word) => lookup[word.group(0)!] ?? word.group(0)!,
    );
  }
}

class KwikExtractor {
  KwikExtractor({JsPacker? packer}) : _packer = packer ?? const JsPacker();

  final JsPacker _packer;

  static final RegExp _m3u8Pattern = RegExp(
    r'''(https?://[^\s'"\\>]+(?:uwu\.m3u8|\.m3u8)[^\s'"\\>]*)''',
  );

  static final RegExp _evalStringPattern = RegExp(
    r'''eval\s*\(\s*"((?:[^"\\]|\\.)*)"\s*\)''',
  );

  static final RegExp _sourcePattern = RegExp(
    r'''<source[^>]+src=["']([^"']+\.m3u8[^"']*)["']''',
    caseSensitive: false,
  );

  String? extractM3u8(String html) {
    final direct = _m3u8Pattern.firstMatch(html);
    if (direct != null) return _clean(direct.group(1)!);

    final scripts = RegExp(
      r'<script[^>]*>([\s\S]*?)</script>',
      caseSensitive: false,
    ).allMatches(html).map((m) => m.group(1) ?? '').toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    for (final script in scripts) {
      var current = script;
      for (var round = 0; round < 6; round++) {
        final evalMatch = _evalStringPattern.firstMatch(current);
        if (evalMatch != null) {
          current = _unescapeEvalString(evalMatch.group(1)!);
          continue;
        }
        final unpacked = _packer.unpack(current);
        if (unpacked != current) {
          current = unpacked;
          continue;
        }
        break;
      }
      final match = _m3u8Pattern.firstMatch(current);
      if (match != null) return _clean(match.group(1)!);
    }

    final source = _sourcePattern.firstMatch(html);
    if (source != null) return _clean(source.group(1)!);
    return null;
  }

  String _clean(String raw) => raw.replaceAll(r'\/', '/').replaceAll(r'\', '');

  String _unescapeEvalString(String escaped) {
    try {
      final decoded = jsonDecode('"$escaped"');
      if (decoded is String) return decoded;
    } on FormatException {
      return escaped;
    }
    return escaped;
  }

  void ensureExtractable(String html) {
    final url = extractM3u8(html);
    if (url == null) {
      throw const ExtractionException(
        'No m3u8 URL found in the Kwik page',
      );
    }
  }
}
