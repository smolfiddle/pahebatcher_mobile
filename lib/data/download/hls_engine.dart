import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:lm_video_download/lm_video_download.dart';

import '../../domain/errors.dart';
import '../../domain/hosts.dart';
import '../../domain/models/stream_info.dart';
import '../http/pahe_http_client.dart';

/// A concrete, downloadable HLS rendition: media playlist URL, ordered
/// segment URLs and optional AES-128 decryption parameters.
class HlsPlan {
  const HlsPlan({
    required this.mediaPlaylistUrl,
    required this.segments,
    required this.mediaSequence,
    this.keyUri,
    this.ivHex,
  });

  final Uri mediaPlaylistUrl;
  final List<Uri> segments;
  final int mediaSequence;
  final Uri? keyUri;
  final String? ivHex;

  int get segmentCount => segments.length;
}

/// Wraps the `lm_video_download` HLS primitives (parser, decryptor) behind
/// the app's own pipeline so segment writes stay app-owned (P0/R1 decision).
class HlsEngine {
  HlsEngine({required PaheHttpClient http}) : _http = http;

  final PaheHttpClient _http;

  /// Bounded FIFO key cache (swarm C1-22): entries are evicted on decrypt
  /// failure and when capacity is exceeded, so a rotated key at the same
  /// URI or an unbounded key set cannot poison/thrash the process.
  static const int _keyCacheCapacity = 32;
  final Map<String, Future<Uint8List>> _keyCache = {};

  Future<HlsPlan> resolvePlan(
    StreamInfo stream, {
    String qualityLabel = '1080p',
    CancelToken? cancel,
  }) async {
    final headers = stream.headers;
    var playlistUrl = stream.m3u8Url;
    var content = await _fetchText(playlistUrl, headers, cancel);

    if (HlsParser.isMasterPlaylist(content)) {
      final variants = HlsParser.parseMasterPlaylist(
        content,
        playlistUrl.toString(),
      );
      if (variants.isEmpty) {
        throw const ExtractionException('Master playlist has no variants');
      }
      final chosen = _pickVariant(variants, qualityLabel);
      playlistUrl = Uri.parse(chosen.url);
      content = await _fetchText(playlistUrl, headers, cancel);
    }

    final media = HlsParser.parseMediaPlaylist(content, playlistUrl.toString());
    if (media.segments.isEmpty) {
      throw const ExtractionException('Media playlist has no segments');
    }

    final encryption = media.encryptionKey;
    return HlsPlan(
      mediaPlaylistUrl: playlistUrl,
      segments: media.segments.map(Uri.parse).toList(),
      mediaSequence: media.mediaSequence,
      keyUri: encryption == null ? null : Uri.parse(encryption.url),
      ivHex: encryption?.ivHex,
    );
  }

  /// Fetches one segment and decrypts it when the playlist declared AES-128.
  Future<Uint8List> fetchSegment(
    HlsPlan plan,
    int index, {
    required Map<String, String> headers,
    CancelToken? cancel,
  }) async {
    final data = await _fetchBytes(plan.segments[index], headers, cancel);
    final keyUri = plan.keyUri;
    if (keyUri == null) return data;

    // Fetch the key without the caller's CancelToken (audit N14): a shared
    // key future must not fail for every sharer when one task is paused.
    // Keyed by URI + referer (the same key URL under a different referer is
    // a different fetch context).
    final cacheKey = '$keyUri|${headers['Referer'] ?? ''}';
    final keyFuture = _keyCache.putIfAbsent(cacheKey, () {
      if (_keyCache.length >= _keyCacheCapacity) {
        _keyCache.remove(_keyCache.keys.first);
      }
      return _fetchBytes(keyUri, headers, null);
    });
    final Uint8List keyBytes;
    try {
      keyBytes = await keyFuture;
    } catch (_) {
      _keyCache.remove(cacheKey);
      rethrow;
    }
    if (keyBytes.length != 16) {
      _keyCache.remove(cacheKey);
      throw ExtractionException(
        'Decryption key for ${keyUri.host} is ${keyBytes.length} bytes, '
        'expected 16',
      );
    }
    // Decrypt off the UI isolate (P6.5 PERF-04): the pure-Dart pointycastle
    // AES-CBC pass took ~100-400ms per multi-MB segment on the main isolate,
    // and with the engine deliberately on the main isolate (spec 8.3
    // amendment) that landed on the UI thread. Only primitives cross the
    // boundary; the key config is rebuilt inside.
    try {
      return await decryptSegmentInIsolate(
        data,
        keyBytes,
        keyUri.toString(),
        plan.ivHex,
        index,
        plan.mediaSequence,
      );
    } catch (_) {
      // A decrypt failure likely means a stale/rotated cached key: evict so
      // the next segment re-fetches instead of failing for the process
      // lifetime (swarm C1-22).
      _keyCache.remove(cacheKey);
      rethrow;
    }
  }

  Future<String> _fetchText(
    Uri uri,
    Map<String, String> streamHeaders,
    CancelToken? cancel,
  ) async {
    final data = await _fetchBytes(uri, streamHeaders, cancel);
    return utf8.decode(data, allowMalformed: true);
  }

  Future<Uint8List> _fetchBytes(
    Uri uri,
    Map<String, String> streamHeaders,
    CancelToken? cancel,
  ) async {
    final response = await _http.getBytes(
      uri,
      userAgent: streamHeaders['User-Agent'],
      referer: streamHeaders['Referer'],
      cancelToken: cancel,
    );
    final data = response.data;
    if (data == null || data.isEmpty) {
      throw NetworkException('Empty payload from ${uri.host}');
    }
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  static HlsVariantStream _pickVariant(
    List<HlsVariantStream> variants,
    String qualityLabel,
  ) {
    final target = qualityFromLabel(qualityLabel);

    HlsVariantStream? best;
    int? bestHeight;
    HlsVariantStream? lowest;
    int? lowestHeight;

    for (final variant in variants) {
      final height = _height(variant.resolution);
      if (height == null) continue;
      if (height <= target && (bestHeight == null || height > bestHeight)) {
        best = variant;
        bestHeight = height;
      }
      if (lowestHeight == null || height < lowestHeight) {
        lowest = variant;
        lowestHeight = height;
      }
    }
    return best ?? lowest ?? variants.first;
  }

  static int? _height(String? resolution) {
    if (resolution == null) return null;
    final match = RegExp(r'(\d+)x(\d+)').firstMatch(resolution);
    if (match != null) return int.tryParse(match.group(2)!);
    return int.tryParse(resolution);
  }
}

/// Decrypts one segment off the main isolate (P6.5 PERF-04). Top-level so
/// the [Isolate.run] closure captures no receiver state — an instance-method
/// closure captures `this` (and with it the unsendable key cache) and fails
/// to spawn.
Future<Uint8List> decryptSegmentInIsolate(
  Uint8List data,
  Uint8List keyBytes,
  String keyUrl,
  String? ivHex,
  int segmentIndex,
  int mediaSequenceStart,
) {
  return Isolate.run(() {
    return HlsDecryptor.decrypt(
      encryptedData: data,
      keyBytes: keyBytes,
      keyConfig: HlsEncryptionKey(method: 'AES-128', url: keyUrl, ivHex: ivHex),
      segmentIndex: segmentIndex,
      mediaSequenceStart: mediaSequenceStart,
    );
  });
}
