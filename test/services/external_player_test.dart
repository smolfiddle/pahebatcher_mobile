import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/services/external_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pahebatcher/player');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('opens an existing file through the platform channel', () async {
    final dir = await Directory.systemTemp.createTemp('external_player');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/episode.mp4')..writeAsBytesSync([0, 1]);

    String? openedPath;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'open');
      openedPath = (call.arguments as Map)['path'] as String?;
      return true;
    });

    final result = await const ExternalPlayer().openFile(file.path);

    expect(result.ok, isTrue);
    expect(openedPath, file.path);
  });

  test('missing file is reported without calling the channel', () async {
    var called = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      called = true;
      return true;
    });

    final result = await const ExternalPlayer().openFile('/no/such/file.mp4');

    expect(result.ok, isFalse);
    expect(result.message, 'File not found');
    expect(called, isFalse);
  });
}
