const String kTargetUrl = 'https://animepahe.pw/';

const String kDefaultUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/134.0.0.0 Mobile Safari/537.36';

const List<String> kChallengeMarkers = [
  'cdn-cgi/challenge-platform',
  'cf-chl',
  'Just a moment',
  'Checking your browser',
  'Attention Required! | Cloudflare',
  'You are unable to access',
];

bool isChallengePage(String url, String? html) {
  return kChallengeMarkers.any(
    (marker) => url.contains(marker) || (html?.contains(marker) ?? false),
  );
}

bool looksLikeChallengeBody(String body) {
  return kChallengeMarkers.any(body.contains);
}
