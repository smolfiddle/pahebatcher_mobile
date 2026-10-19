import 'audio_variant.dart';

class StreamInfo {
  const StreamInfo({
    required this.m3u8Url,
    required this.audio,
    required this.headers,
    required this.resolvedAt,
    this.title,
    this.fansub,
    this.ttl,
  });

  final Uri m3u8Url;
  final AudioVariant audio;
  final Map<String, String> headers;
  final DateTime resolvedAt;
  final String? title;
  final String? fansub;
  final Duration? ttl;

  bool get isExpired {
    final lifetime = ttl;
    if (lifetime == null) return false;
    return DateTime.now().difference(resolvedAt) > lifetime;
  }
}
