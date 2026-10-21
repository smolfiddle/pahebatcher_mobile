import 'dart:async';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../domain/models/download_task.dart';

/// Entry point for the task isolate; the handler is intentionally a no-op
/// (spec 8.3 amendment): the service exists to keep the process prioritized
/// and to show the aggregate notification.
@pragma('vm:entry-point')
void downloadServiceStartCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveTaskHandler());
}

class _KeepAliveTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// Owns the download foreground service: start on first active task, throttled
/// notification updates, stop when the queue drains (FR-10.1).
class DownloadNotificationService {
  DownloadNotificationService({
    DateTime Function()? clock,
    this.minUpdateInterval = const Duration(seconds: 1),
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration minUpdateInterval;

  DateTime? _lastUpdate;
  String? _lastText;
  String? _pendingText;
  Timer? _pendingTimer;

  Future<void> _opLock = Future<void>.value();

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final result = _opLock.then((_) => action());
    _opLock = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static void init() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'pahebatcher_downloads',
        channelName: 'Downloads',
        channelDescription: 'Active episode downloads',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: false,
        stopWithTask: true,
      ),
    );
  }

  /// Starts the service when needed and refreshes the notification text.
  /// Serialized through [_synchronized] (audit N7) to prevent interleaved
  /// start/stop races from unawaited listener calls.
  Future<void> ensureRunning(String text) {
    return _synchronized(() async {
      if (await FlutterForegroundTask.isRunningService) {
        await _push(text, force: false);
        return;
      }
      if (await FlutterForegroundTask.checkNotificationPermission() !=
          NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
      final result = await FlutterForegroundTask.startService(
        serviceTypes: const [ForegroundServiceTypes.dataSync],
        notificationTitle: 'PaheBatcher downloads',
        notificationText: text,
        callback: downloadServiceStartCallback,
      );
      if (result is ServiceRequestFailure) {
        _lastUpdate = null;
        return;
      }
      _lastUpdate = _clock();
      _lastText = text;
    });
  }

  Future<void> stop() {
    return _synchronized(() async {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      _lastUpdate = null;
      _lastText = null;
    });
  }

  Future<void> _push(String text, {required bool force}) async {
    if (text == _lastText) return;
    final now = _clock();
    final last = _lastUpdate;
    if (!force && last != null && now.difference(last) < minUpdateInterval) {
      // Trailing-edge debounce (audit N30): defer instead of dropping so
      // the notification never freezes on a stale line.
      _pendingText = text;
      _pendingTimer ??= Timer(minUpdateInterval, () {
        final pending = _pendingText;
        _pendingTimer = null;
        _pendingText = null;
        if (pending != null && pending != _lastText) {
          // Re-enter the operation lock so debounce cannot race stop().
          unawaited(_synchronized(() async {
            await _push(pending, force: true);
          }));
        }
      });
      return;
    }
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pendingText = null;
    final result = await FlutterForegroundTask.updateService(
      notificationText: text,
    );
    if (result is! ServiceRequestFailure) {
      _lastUpdate = now;
      _lastText = text;
    }
  }

  /// Aggregate progress line shared by the notification and the UI header.
  static String describe(List<DownloadTask> tasks) {
    final runnable = tasks.where((task) => task.isRunnable).toList();
    if (runnable.isEmpty) return 'Idle';
    final downloading = runnable
        .where((task) => task.state == TaskState.downloading)
        .length;
    final queued = runnable.length - downloading;
    final total = runnable.fold<int>(0, (sum, task) => sum + task.totalSegments);
    final done = runnable.fold<int>(
      0,
      (sum, task) => sum + task.completedSegments,
    );
    final percent = total <= 0 ? 0 : (done * 100 / total).round();
    return [
      if (downloading > 0) '$downloading downloading',
      if (queued > 0) '$queued queued',
      '$percent%',
    ].join(' \u00b7 ');
  }
}
