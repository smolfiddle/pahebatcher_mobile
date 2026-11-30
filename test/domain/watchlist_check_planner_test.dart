import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/watchlist_check_planner.dart';

void main() {
  AnimeRelease release(int number) => AnimeRelease(
    number: number,
    sessionId: 'ep-$number',
    animeSessionId: 'anime-1',
    audio: AudioVariant.sub,
    playUrl: Uri.parse('https://animepahe.pw/play/anime-1/ep-$number'),
  );

  test('history wins over disk and is a sticky skip', () {
    final plan = planWatchlistCheck(
      releases: [release(1), release(2), release(3)],
      downloadedNumbers: const {1},
      existingNumbers: const {1, 2},
    );
    expect(plan.skippedDeleted, [1]);
    expect(plan.alreadyDownloaded, [2]);
    expect(plan.download.map((r) => r.number), [3]);
  });

  test('folder deletion does not clear history', () {
    final plan = planWatchlistCheck(
      releases: [release(5)],
      downloadedNumbers: const {5},
      existingNumbers: const {},
    );
    expect(plan.skippedDeleted, [5]);
    expect(plan.download, isEmpty);
  });

  test('existing file backfills as already downloaded', () {
    final plan = planWatchlistCheck(
      releases: [release(1)],
      downloadedNumbers: const {},
      existingNumbers: const {1},
    );
    expect(plan.alreadyDownloaded, [1]);
    expect(plan.download, isEmpty);
  });

  test('duplicate release sessions collapse to one episode', () {
    final dub = release(2).copyWith(audio: AudioVariant.dub);
    final plan = planWatchlistCheck(
      releases: [release(2), dub],
      downloadedNumbers: const {},
      existingNumbers: const {},
    );
    expect(plan.download, hasLength(1));
  });
}
