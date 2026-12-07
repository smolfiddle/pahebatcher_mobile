import 'package:html/parser.dart' as html_parser;

import '../../domain/errors.dart';
import '../../domain/hosts.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/audio_variant.dart';

class ResolutionEntry {
  const ResolutionEntry({
    required this.height,
    required this.kwikUrl,
    required this.isDub,
    required this.fansub,
  });

  final int height;
  final String kwikUrl;
  final bool isDub;
  final String fansub;
}

class AnimePaheParser {
  const AnimePaheParser();

  List<Anime> parseSearch(Map<String, dynamic> json, {required Uri base}) {
    final raw = json['data'];
    if (raw is! List) return const [];
    final results = raw
        .whereType<Map<String, dynamic>>()
        .map((item) => parseSearchItem(item, base: base))
        .whereType<Anime>()
        .toList();
    // Drift tripwire (swarm C2-11, mirrors the release-path ARCH-02 guard):
    // a non-empty data list that parses to zero items means the site shape
    // changed — surface a diagnosable error instead of a silent
    // "no results". A genuinely empty result set (data: []) stays empty.
    if (raw.isNotEmpty && results.isEmpty) {
      throw const ParseException(
        'Search payload listed items but none parsed; '
        'the site shape may have changed',
      );
    }
    return results;
  }

  Anime? parseSearchItem(Map<String, dynamic> item, {required Uri base}) {
    final session = _string(item['session']);
    final title = _string(item['title']);
    if (session == null || title == null) return null;
    return Anime(
      sessionId: session,
      title: title,
      pageUrl: base.replace(path: '/anime/$session'),
      posterUrl: _string(item['poster']),
      year: _int(item['year']),
      type: _string(item['type']),
      episodeCount: _int(item['episodes']),
    );
  }

  AnimeDetail? parseReleasePage(
    Map<String, dynamic> json, {
    required Uri base,
    required String animeSessionId,
    required Anime fallbackAnime,
  }) {
    final raw = json['data'];
    if (raw is! List) {
      throw const ParseException('Release payload has no data list');
    }

    final animeJson = json['anime'];
    final anime = animeJson is Map<String, dynamic>
        ? parseSearchItem({
                ...animeJson,
                'session': animeSessionId,
              }, base: base) ??
              fallbackAnime
        : fallbackAnime;

    final releases = <AnimeRelease>[];
    for (final item in raw.whereType<Map<String, dynamic>>()) {
      final release = _parseReleaseItem(
        item,
        base: base,
        animeSessionId: animeSessionId,
      );
      if (release != null) releases.add(release);
    }

    final lastPage = _int(json['last_page']) ?? 1;
    final currentPage = _int(json['current_page']) ?? 1;
    final total = _int(json['total']) ?? releases.length;

    return AnimeDetail(
      anime: anime,
      releases: releases,
      currentPage: currentPage,
      lastPage: lastPage,
      totalEpisodes: total,
    );
  }

  AnimeRelease? _parseReleaseItem(
    Map<String, dynamic> item, {
    required Uri base,
    required String animeSessionId,
  }) {
    final session = _string(item['session']);
    if (session == null) return null;

    final number = _num(item['episode']);
    if (number == null) return null;

    var audio = (_string(item['audio']) ?? 'jpn').toLowerCase();
    final title = _string(item['title']);
    final lowered = title?.toLowerCase() ?? '';
    if (audio == 'jpn' && lowered.contains('dub')) {
      audio = 'eng';
    } else if (audio == 'eng' && lowered.contains('sub')) {
      audio = 'jpn';
    }

    return AnimeRelease(
      number: number.round(),
      sessionId: session,
      animeSessionId: animeSessionId,
      audio: audio == 'eng' ? AudioVariant.dub : AudioVariant.sub,
      playUrl: base.replace(path: '/play/$animeSessionId/$session'),
      title: title == null || title == '?' ? null : title,
      fansub: _string(item['fansub']),
      snapshotUrl: _snapshot(_string(item['snapshot'])),
      edition: _string(item['edition']),
    );
  }

  String? _snapshot(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return null;
  }

  List<ResolutionEntry> parseResolutionButtons(String html) {
    final document = html_parser.parse(html);
    final menu = document.querySelector('#resolutionMenu');
    if (menu == null) return const [];

    final entries = <ResolutionEntry>[];
    for (final button in menu.querySelectorAll('button')) {
      final src = button.attributes['data-src'];
      if (src == null || !kwikUrlPattern.hasMatch(src)) continue;

      int? height = int.tryParse(button.attributes['data-resolution'] ?? '');
      if (height == null) {
        final text = button.text.trim();
        final match = RegExp(
          r'^(\d+)\s*p',
          caseSensitive: false,
        ).firstMatch(text);
        if (match == null) continue;
        height = int.tryParse(match.group(1)!);
      }
      if (height == null) continue;

      // `data-audio` is authoritative (live play pages use jpn/eng). Only
      // when it is absent do we fall back to the scoped class/text signals
      // from the reference implementation. The old check scanned the WHOLE
      // attribute dump for "eng", so a fansub name or a Kwik URL containing
      // "eng" mislabeled every SUB button as DUB — the observed "defaults to
      // dub even though SUB exists" defect (2026-11-03).
      final dataAudio = button.attributes['data-audio']?.trim().toLowerCase();
      final classAttr = button.attributes['class']?.toLowerCase() ?? '';
      final text = button.text.toLowerCase();
      final isDub = dataAudio != null && dataAudio.isNotEmpty
          ? dataAudio == 'eng' || dataAudio == 'english' || dataAudio == 'dub'
          : classAttr.contains('eng') || text.contains('dub');

      final fansub =
          button.attributes['data-fansub'] ??
          button.text.split('\u00b7').first.trim();

      entries.add(
        ResolutionEntry(
          height: height,
          kwikUrl: src,
          isDub: isDub,
          fansub: fansub,
        ),
      );
    }
    return entries;
  }

  String? _string(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  num? _num(Object? value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value.trim());
    return null;
  }
}
