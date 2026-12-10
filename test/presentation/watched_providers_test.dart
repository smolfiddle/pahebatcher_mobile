import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/presentation/providers/watched_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // Indicator-only since the 2026-12-10 owner revision: the controller
  // exposes no manual toggle; marks arrive via markWatchedQuietly after
  // playback starts.
  test('controller auto-marks and counts watched episodes', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(watchedProvider.notifier);
    // Let the constructor load settle.
    await Future<void>.delayed(Duration.zero);

    expect(controller.isWatched('Naruto', 1), isFalse);
    await controller.markWatchedQuietly('Naruto', 1);
    expect(controller.isWatched('Naruto', 1), isTrue);

    await controller.markWatchedQuietly('Naruto', 2);
    expect(controller.watchedCount('Naruto', [1, 2, 3]), 2);
    expect(controller.watchedCount('One Piece', [1, 2, 3]), 0);
  });
}
