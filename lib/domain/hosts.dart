/// Single source for site/media host policy (P6.5 ARCH-11): the kwik TLD
/// list, the site host list and quality-label parsing previously lived in
/// three copies each, so adding a mirror meant editing up to nine places.
library;

/// Canonical site origin used for referers and the challenge WebView.
const String kTargetUrl = 'https://animepahe.pw/';

/// AnimePahe mirrors probed in order on failure.
const List<String> kSiteHosts = [
  'animepahe.pw',
  'animepahe.com',
  'animepahe.org',
];

const String _kwikTlds = 'si|cx|pw|gg|me|net|to|in|cc';

/// Matches any animepahe mirror host.
final RegExp siteHostPattern = RegExp(
  r'^(?:[a-z0-9-]+\.)*animepahe\.(?:pw|com|org)$',
);

/// Matches a bare Kwik host.
final RegExp kwikHostPattern = RegExp(
  '^(?:[a-z0-9-]+\\.)*kwik\\.($_kwikTlds)\$',
);

/// Matches a Kwik URL with scheme (play-page `data-src` checks).
final RegExp kwikUrlPattern = RegExp(
  'https?://(?:[a-z0-9-]+\\.)*kwik\\.($_kwikTlds)/',
  caseSensitive: false,
);

/// Matches a Kwik episode link embedded on a play page.
final RegExp kwikLinkPattern = RegExp(
  'data-src=["\']?(https?://kwik\\.($_kwikTlds)/[ef]/\\w+)["\']?',
  caseSensitive: false,
);

/// Extracts the target height from a quality label such as `1080p`.
int qualityFromLabel(String? label, {int fallback = 1080}) {
  return int.tryParse(
        RegExp(r'\d+').firstMatch(label ?? '')?.group(0) ?? '',
      ) ??
      fallback;
}
