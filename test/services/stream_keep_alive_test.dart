import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/services/stream_keep_alive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pahebatcher/stream');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('starts and stops the native playback service', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });

    await const StreamKeepAlive().start('  Episode 3  ');
    await const StreamKeepAlive().stop();

    expect(calls.map((call) => call.method), [
      'startStreamService',
      'stopStreamService',
    ]);
    expect((calls.first.arguments as Map)['title'], 'Episode 3');
  });

  test('falls back to a non-empty notification title', () async {
    String? title;
    messenger.setMockMethodCallHandler(channel, (call) async {
      title = (call.arguments as Map)['title'] as String?;
      return true;
    });

    await const StreamKeepAlive().start('   ');

    expect(title, 'episode');
  });

  test('start reports a platform failure', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'stream_service_failed');
    });

    await expectLater(
      const StreamKeepAlive().start('Episode 3'),
      throwsA(isA<PlatformException>()),
    );
  });

  test('stop swallows cleanup failures', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'stop_failed');
    });

    await expectLater(const StreamKeepAlive().stop(), completes);
  });
}
