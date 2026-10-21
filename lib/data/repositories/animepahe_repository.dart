import 'package:dio/dio.dart';

import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/audio_variant.dart';
import '../../domain/models/stream_info.dart';
import '../cache/ttl_cache.dart';
import '../http/pahe_http_client.dart';
import '../scraping/animepahe_parser.dart';
import '../scraping/kwik_extractor.dart';

abstract class AnimePaheRepository {
  Future<List<Anime>> search(String query, {CancelToken? cancel});
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
  });
  Future<StreamInfo> resolveStream(
    AnimeRelease release, {
    int quality = 1080,
    CancelToken? cancel,
  });

  /// Which audio tracks this episode actually offers. AnimePahe pages list a
  /// single audio in the episode feed, but the play page exposes one Kwik
  /// link set per available language.
  Future<Set<AudioVariant>> availableAudio(
    AnimeRelease release, {
    CancelToken? cancel,
  });
}

class DefaultAnimePaheRepository implements AnimePaheRepository {
  DefaultAnimePaheRepository({
    required PaheHttpClient http,
    required TtlCache<String, List<Anime>> searchCache,
    AnimePaheParser? parser,
    KwikExtractor? kwik,
    List<String>? hosts,
    DateTime Function()? clock,
  }) : _http = http,
       _searchCache = searchCache,
       _parser = parser ?? const AnimePaheParser(),
       _kwik = kwik ?? KwikExtractor(),
       _hosts =
           hosts ?? const ['animepahe.pw', 'animepahe.com', 'animepahe.org'],
       _clock = clock ?? DateTime.now;

  static final RegExp _kwikLinkPattern = RegExp(
    r'''data-src=["']?(https?://kwik\.(?:si|cx|pw|gg|me|net|to|in|cc)/[ef]/\w+)["']?''',
    caseSensitive: false,
  );

  final PaheHttpClient _http;
  final TtlCache<String, List<Anime>> _searchCache;
  final AnimePaheParser _parser;
  final KwikExtractor _kwik;
  final List<String> _hosts;
  final DateTime Function() _clock;

  String? _activeHost;

  /// Alternate AnimePahe session IDs that list the same series, one per audio
  /// language. The release feed only lists the session that was opened.
  final Map<String, List<String>> _variantSessions = {};
  final Map<String, Set<AudioVariant>> _audioAvailability = {};

  List<String> get _hostOrder {
    final active = _activeHost;
    if (active == null) return _hosts;
    return [active, ..._hosts.where((host) => host != active)];
  }

  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return const [];

    final cached = _searchCache.get(normalized);
    if (cached != null) return cached;

    Object? lastError;
    for (final host in _hostOrder) {
      final base = Uri.parse('https://$host');
      final uri = base.replace(
        path: '/api',
        queryParameters: {'m': 'search', 'q': normalized},
      );
      try {
        final json = await _http.getJson(uri, cancelToken: cancel);
        final results = _parser.parseSearch(json, base: base);
        _activeHost = host;
        _searchCache.set(normalized, results);
        return results;
      } on ChallengeRequiredException {
        rethrow;
      } on AppException catch (error) {
        lastError = error;
      }
    }
    throw lastError is AppException
        ? lastError
        : const NetworkException('Search failed on all hosts');
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
  }) async {
    Object? lastError;
    for (final host in _hostOrder) {
      final base = Uri.parse('https://$host');
      try {
        final primary = await _fetchDetail(base, sessionId, page, cancel);
        var sessions = _variantSessions[sessionId];
        if (page == 1) {
          sessions = await _discoverSessions(primary, cancel: cancel);
          _variantSessions[sessionId] = sessions;
        } else {
          sessions ??= [sessionId];
        }

        var merged = primary;
        for (final variant in sessions) {
          if (variant == sessionId) continue;
          try {
            final extra = await _fetchDetail(base, variant, page, cancel);
            merged = _merge(merged, extra);
          } on AppException {
            // A variant page is optional; keep the releases already loaded.
          }
        }
        _activeHost = host;
        return merged;
      } on ChallengeRequiredException {
        rethrow;
      } on AppException catch (error) {
        lastError = error;
      }
    }
    throw lastError is AppException
        ? lastError
        : const NetworkException('Episode list failed on all hosts');
  }

  Future<AnimeDetail> _fetchDetail(
    Uri base,
    String sessionId,
    int page,
    CancelToken? cancel,
  ) async {
    Object? lastError;
    final primary = base.replace(
      path: '/api',
      queryParameters: {
        'm': 'release',
        'id': sessionId,
        'sort': 'episode_asc',
        'page': '$page',
      },
    );
    try {
      final json = await _http.getJson(primary, cancelToken: cancel);
      return _detailFrom(json, base, sessionId, page);
    } on ChallengeRequiredException {
      rethrow;
    } on AppException catch (error) {
      lastError = error;
    }

    final alternative = base.replace(
      path: '/api/$sessionId/releases',
      queryParameters: {'sort': 'episode_asc', 'page': '$page'},
    );
    try {
      final json = await _http.getJson(alternative, cancelToken: cancel);
      return _detailFrom(json, base, sessionId, page);
    } on ChallengeRequiredException {
      rethrow;
    } on AppException catch (error) {
      lastError = error;
    }
    throw lastError is AppException
        ? lastError
        : const NetworkException('Episode list failed');
  }

  /// Finds the SUB and DUB sessions for the same series. AnimePahe search
  /// returns one result per session, with an identical title.
  Future<List<String>> _discoverSessions(
    AnimeDetail primary, {
    CancelToken? cancel,
  }) async {
    final ownId = primary.anime.sessionId;
    final title = _normalizeTitle(primary.anime.title);
    if (title.isEmpty || title == _normalizeTitle('Anime $ownId')) {
      return [ownId];
    }
    try {
      final results = await search(primary.anime.title, cancel: cancel);
      final sessions = <String>{ownId};
      for (final result in results) {
        if (_normalizeTitle(result.title) == title) {
          sessions.add(result.sessionId);
        }
      }
      return sessions.toList(growable: false);
    } on AppException {
      return [ownId];
    }
  }

  static String _normalizeTitle(String title) {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'[^\w\s]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  AnimeDetail _merge(AnimeDetail base, AnimeDetail extra) {
    final releases = [...base.releases];
    final seen = {
      for (final release in releases) '${release.number}:${release.audio.name}',
    };
    for (final release in extra.releases) {
      if (seen.add('${release.number}:${release.audio.name}')) {
        releases.add(release);
      }
    }
    return AnimeDetail(
      anime: base.anime,
      releases: releases,
      currentPage: base.currentPage,
      lastPage: base.lastPage > extra.lastPage ? base.lastPage : extra.lastPage,
      totalEpisodes: base.totalEpisodes > extra.totalEpisodes
          ? base.totalEpisodes
          : extra.totalEpisodes,
    );
  }

  AnimeDetail _detailFrom(
    Map<String, dynamic> json,
    Uri base,
    String sessionId,
    int requestedPage,
  ) {
    final fallback = Anime(
      sessionId: sessionId,
      title: 'Anime $sessionId',
      pageUrl: base.replace(path: '/anime/$sessionId'),
    );
    final detail = _parser.parseReleasePage(
      json,
      base: base,
      animeSessionId: sessionId,
      fallbackAnime: fallback,
    );
    if (detail == null) {
      throw const ParseException('Episode payload could not be parsed');
    }
    if (detail.currentPage != requestedPage && detail.releases.isEmpty) {
      throw ParseException('Page $requestedPage returned no episodes');
    }
    return detail;
  }

  @override
  Future<Set<AudioVariant>> availableAudio(
    AnimeRelease release, {
    CancelToken? cancel,
  }) async {
    final key = release.playUrl.toString();
    final cached = _audioAvailability[key];
    if (cached != null) return cached;

    final playResponse = await _http.getText(
      release.playUrl,
      cancelToken: cancel,
    );
    final entries = _parser.parseResolutionButtons(playResponse.data ?? '');
    if (entries.isEmpty) return {release.audio};
    final available = entries
        .map((entry) => entry.isDub ? AudioVariant.dub : AudioVariant.sub)
        .toSet();
    _audioAvailability[key] = available;
    return available;
  }

  @override
  Future<StreamInfo> resolveStream(
    AnimeRelease release, {
    int quality = 1080,
    CancelToken? cancel,
  }) async {
    final playResponse = await _http.getText(
      release.playUrl,
      cancelToken: cancel,
    );
    final html = playResponse.data ?? '';

    final entries = _parser.parseResolutionButtons(html);
    final targetDub = release.audio == AudioVariant.dub;

    late String kwikUrl;
    var isDub = targetDub;
    String? fansub = release.fansub;

    if (entries.isNotEmpty) {
      var candidates = entries.where((e) => e.isDub == targetDub).toList();
      if (candidates.isEmpty) {
        candidates = entries;
      }
      candidates.sort((a, b) => b.height.compareTo(a.height));
      final chosen = candidates.firstWhere(
        (entry) => entry.height <= quality,
        orElse: () => candidates.last,
      );
      kwikUrl = chosen.kwikUrl;
      isDub = chosen.isDub;
      fansub = chosen.fansub.isNotEmpty ? chosen.fansub : fansub;
    } else {
      final fallback = _kwikLinkPattern.firstMatch(html);
      if (fallback == null) {
        throw const ExtractionException('No Kwik link found on play page');
      }
      kwikUrl = fallback.group(1)!;
    }

    final kwikUri = Uri.parse(kwikUrl);
    final userAgent = await _http.clearanceUserAgent();
    final kwikPage = await _http.getText(
      kwikUri,
      cancelToken: cancel,
      attachClearance: false,
      userAgent: userAgent,
      referer: release.playUrl.toString(),
    );
    final m3u8 = _kwik.extractM3u8(kwikPage.data ?? '');
    if (m3u8 == null) {
      throw ExtractionException('Could not unpack Kwik page at $kwikUri');
    }

    return StreamInfo(
      m3u8Url: Uri.parse(m3u8),
      audio: isDub ? AudioVariant.dub : AudioVariant.sub,
      headers: {'User-Agent': userAgent, 'Referer': kwikUri.toString()},
      resolvedAt: _clock(),
      ttl: const Duration(hours: 1),
      title: release.title,
      fansub: fansub,
    );
  }
}
