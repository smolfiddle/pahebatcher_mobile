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

    String? openedLocation;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'open');
      openedLocation = (call.arguments as Map)['uri'] as String?;
      return true;
    });

    final result = await const ExternalPlayer().openFile(file.path);

    expect(result.ok, isTrue);
    expect(openedLocation, Uri.file(file.path).toString());
  });

  test('opens a MediaStore content URI without a file check', () async {
    String? openedLocation;
    messenger.setMockMethodCallHandler(channel, (call) async {
      openedLocation = (call.arguments as Map)['uri'] as String?;
      return true;
    });

    final result = await const ExternalPlayer().openFile(
      'content://media/external/downloads/42',
    );

    expect(result.ok, isTrue);
    expect(openedLocation, 'content://media/external/downloads/42');
  });

  test('opens a stream URL through the platform channel', () async {
    String? method;
    String? openedLocation;
    messenger.setMockMethodCallHandler(channel, (call) async {
      method = call.method;
      openedLocation = (call.arguments as Map)['uri'] as String?;
      return true;
    });

    final result = await const ExternalPlayer().openStream(
      'https://cdn.example.com/master.m3u8',
    );

    expect(result.ok, isTrue);
    expect(method, 'openStream');
    expect(openedLocation, 'https://cdn.example.com/master.m3u8');
  });

  test('reports when no stream player is installed at all', () async {
    // Native side: pinned mpv intent not found AND chooser not found.
    // The Dart layer only surfaces the message.
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: 'player_missing',
        message: 'Install mpv or another video player to stream',
      );
    });

    final result = await const ExternalPlayer().openStream(
      'http://127.0.0.1:9000/token/index.m3u8',
    );

    expect(result.ok, isFalse);
    expect(result.message, 'Install mpv or another video player to stream');
  });

  test('rejects a non-HTTP stream URL without calling the channel', () async {
    var called = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      called = true;
      return true;
    });

    final result = await const ExternalPlayer().openStream(
      'file:///tmp/a.m3u8',
    );

    expect(result.ok, isFalse);
    expect(result.message, 'Invalid stream URL');
    expect(called, isFalse);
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
