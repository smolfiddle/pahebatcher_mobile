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

  test('weak marker in a JSON body is not a challenge (C2-10)', () {
    // A legitimate title/body containing the phrase must not invalidate a
    // valid clearance: weak markers require an HTML body.
    expect(
      looksLikeChallengeBody('{"title":"Just a moment in Tokyo"}'),
      isFalse,
    );
    expect(
      looksLikeChallengeBody('{"data":[{"title":"Checking your browser"}]}'),
      isFalse,
    );
  });

  test('weak marker in an HTML body is a challenge', () {
    expect(
      looksLikeChallengeBody('<html><title>Just a moment...</title></html>'),
      isTrue,
    );
  });

  test('strong marker anywhere is a challenge', () {
    expect(
      looksLikeChallengeBody('{"x":"cdn-cgi/challenge-platform/h"}'),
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
