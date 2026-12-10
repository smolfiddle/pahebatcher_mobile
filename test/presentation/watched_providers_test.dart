import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/presentation/providers/watched_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('controller toggles, auto-marks and unmarks episodes', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(watchedProvider.notifier);
    // Let the constructor load settle.
    await Future<void>.delayed(Duration.zero);

    expect(controller.isWatched('Naruto', 1), isFalse);
    expect(await controller.toggle('Naruto', 1), isTrue);
    expect(controller.isWatched('Naruto', 1), isTrue);
    expect(await controller.toggle('Naruto', 1), isFalse);

    await controller.markWatchedQuietly('Naruto', 2);
    expect(controller.isWatched('Naruto', 2), isTrue);
    expect(controller.watchedCount('Naruto', [1, 2, 3]), 1);

    await controller.setWatchedMany('Naruto', [2, 3], true);
    expect(controller.watchedCount('Naruto', [1, 2, 3]), 2);
  });
}
