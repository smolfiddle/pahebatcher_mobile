export '../../domain/hosts.dart' show kTargetUrl;

const String kDefaultUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/134.0.0.0 Mobile Safari/537.36';

/// Strong markers: Cloudflare platform paths that essentially never occur
/// in legitimate content.
const List<String> kStrongChallengeMarkers = [
  'cdn-cgi/challenge-platform',
  'cf-chl',
];

/// Weak markers: human-readable phrases that legitimately appear inside
/// titles/descriptions (e.g. an anime literally titled after the phrase).
/// These only count when the body is actually HTML (swarm C2-10 — a plain
/// substring check on every text response invalidated valid clearances).
const List<String> kWeakChallengeMarkers = [
  'Just a moment',
  'Checking your browser',
  'Attention Required! | Cloudflare',
  'You are unable to access',
];

const List<String> kChallengeMarkers = [
  ...kStrongChallengeMarkers,
  ...kWeakChallengeMarkers,
];

bool _looksHtml(String body) {
  final trimmed = body.trimLeft();
  return trimmed.startsWith('<');
}

bool isChallengePage(String url, String? html) {
  if (kStrongChallengeMarkers.any(
    (marker) => url.contains(marker) || (html?.contains(marker) ?? false),
  )) {
    return true;
  }
  if (html == null || !_looksHtml(html)) return false;
  return kWeakChallengeMarkers.any(html.contains);
}

bool looksLikeChallengeBody(String body) {
  if (kStrongChallengeMarkers.any(body.contains)) return true;
  if (!_looksHtml(body)) return false;
  return kWeakChallengeMarkers.any(body.contains);
}
