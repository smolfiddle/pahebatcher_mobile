const String kTargetUrl = 'https://animepahe.pw/';

const List<String> kChallengeMarkers = [
  'cdn-cgi/challenge-platform',
  'cf-chl',
  'Just a moment',
  'Checking your browser',
];

bool isChallengePage(String url, String? html) {
  return kChallengeMarkers.any(
    (marker) => url.contains(marker) || (html?.contains(marker) ?? false),
  );
}

bool looksLikeChallengeBody(String body) {
  return kChallengeMarkers.any(body.contains);
}
