import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/watched_repository.dart';
import 'package:pahebatcher/domain/title_key.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('key is title+episode, audio/session independent', () {
    expect(watchedEpisodeKey('Naruto: Shippuden', 5), 'naruto shippuden|5');
    expect(
      watchedEpisodeKey('NARUTO  SHIPPUDEN!', 5),
      watchedEpisodeKey('naruto shippuden', 5),
    );
    expect(
      isWatchedEpisode({'naruto shippuden|5'}, 'Naruto Shippuden', 5),
      isTrue,
    );
    expect(
      isWatchedEpisode({'naruto shippuden|5'}, 'Naruto Shippuden', 6),
      isFalse,
    );
  });

  test('mark, unmark and batch round-trip through preferences', () async {
    final repository = WatchedRepository();
    await repository.markWatched('Naruto', 1);
    await repository.markWatched('Naruto', 2);
    await repository.setWatchedMany('Naruto', [3, 4], true);
    expect(await repository.load(), hasLength(4));

    await repository.markUnwatched('Naruto', 2);
    await repository.setWatchedMany('Naruto', [1, 3], false);
    expect(await repository.load(), {'naruto|4'});
  });

  test('concurrent marks do not lose each other', () async {
    final repository = WatchedRepository();
    await Future.wait([
      repository.markWatched('Naruto', 1),
      repository.markWatched('Naruto', 2),
      repository.markWatched('Bleach', 1),
    ]);
    final loaded = await repository.load();
    expect(loaded, containsAll(<String>['naruto|1', 'naruto|2', 'bleach|1']));
  });

  test('non-positive episode numbers are ignored', () async {
    final repository = WatchedRepository();
    await repository.markWatched('Naruto', 0);
    await repository.setWatchedMany('Naruto', [-1, 2], true);
    expect(await repository.load(), {'naruto|2'});
  });
}
