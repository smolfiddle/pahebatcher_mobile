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
       _hosts = hosts ?? const ['animepahe.pw', 'animepahe.com', 'animepahe.org'],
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
        final detail = _detailFrom(json, base, sessionId, page);
        _activeHost = host;
        return detail;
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
        final detail = _detailFrom(json, base, sessionId, page);
        _activeHost = host;
        return detail;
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
    final playResponse = await _http.getText(
      release.playUrl,
      cancelToken: cancel,
    );
    final entries = _parser.parseResolutionButtons(playResponse.data ?? '');
    if (entries.isEmpty) return {release.audio};
    return entries
        .map((entry) => entry.isDub ? AudioVariant.dub : AudioVariant.sub)
        .toSet();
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
      final chosen =
          candidates.firstWhere(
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
      headers: {
        'User-Agent': userAgent,
        'Referer': kwikUri.toString(),
      },
      resolvedAt: _clock(),
      title: release.title,
      fansub: fansub,
    );
  }
}
