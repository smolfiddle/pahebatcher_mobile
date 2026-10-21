import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/http/challenge_detection.dart';

void main() {
  test('detects challenge markers in URL', () {
    expect(
      isChallengePage(
        'https://animepahe.pw/cdn-cgi/challenge-platform/x',
        null,
      ),
      isTrue,
    );
  });

  test('detects challenge markers in HTML', () {
    expect(
      isChallengePage(
        'https://animepahe.pw/',
        '<title>Just a moment...</title>',
      ),
      isTrue,
    );
  });

  test('normal page is not a challenge', () {
    expect(
      isChallengePage(
        'https://animepahe.pw/anime/abc',
        '<html>AnimePahe</html>',
      ),
      isFalse,
    );
  });
}
