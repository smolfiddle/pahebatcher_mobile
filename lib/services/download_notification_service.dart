import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../domain/models/download_task.dart';

/// Notification action identifiers (FR-10.2).
class DownloadNotificationAction {
  static const pauseAll = 'pause_all';
  static const resumeAll = 'resume_all';
  static const stop = 'stop';
}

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
  void onNotificationButtonPressed(String id) {
    // The service isolate cannot call the repository; forward to the UI
    // isolate where DownloadNotificationService owns the action handlers.
    FlutterForegroundTask.sendDataToMain(id);
  }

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

  static const MethodChannel _channel = MethodChannel('pahebatcher/player');

  /// Shows a standalone dismissible completion notification (FR-10.3).
  /// [taskId] gives the native side a stable per-episode identity so a
  /// re-post replaces instead of piling up distinct shade entries.
  static Future<void> showCompletion(
    String title,
    String body, {
    String? taskId,
  }) async {
    try {
      await _channel.invokeMethod<bool>('showCompletion', {
        'title': title,
        'body': body,
        'taskId': taskId,
      });
    } on PlatformException {
      // Notification is best-effort; the download itself already succeeded.
    } on MissingPluginException {
      // Non-Android test host.
    }
  }

  /// Set by the repository provider so notification actions can control the
  /// queue without holding a reference to the widget tree.
  static Future<void> Function(String action)? onAction;

  static void init() {
    FlutterForegroundTask.addTaskDataCallback((data) {
      if (data is String) unawaited(onAction?.call(data));
    });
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

  /// Meta-data name (AndroidManifest) pointing at the monochrome download
  /// small icon. Without it the foreground-task plugin uses the launcher
  /// icon, which Android renders as a white square in the notification
  /// shade (user report, 2026-12-07).
  static const notificationIcon = NotificationIcon(
    metaDataName: 'pahebatcher_notification_icon',
  );

  /// Starts the service when needed and refreshes the notification text.
  /// Serialized through [_synchronized] (audit N7) to prevent interleaved
  /// start/stop races from unawaited listener calls.
  /// Returns whether the service is confirmed running with [text] shown
  /// (swarm C1-15): callers must not optimistically mark it running before
  /// a successful start, or a start failure wedges the fast-path forever.
  Future<bool> ensureRunning(String text) {
    return _synchronized(() async {
      if (await FlutterForegroundTask.isRunningService) {
        return _push(text, force: false);
      }
      if (await FlutterForegroundTask.checkNotificationPermission() !=
          NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
      final result = await FlutterForegroundTask.startService(
        serviceTypes: const [ForegroundServiceTypes.dataSync],
        notificationTitle: 'PaheBatcher downloads',
        notificationText: text,
        notificationIcon: notificationIcon,
        callback: downloadServiceStartCallback,
        notificationButtons: const [
          NotificationButton(
            id: DownloadNotificationAction.pauseAll,
            text: 'Pause',
          ),
          NotificationButton(
            id: DownloadNotificationAction.resumeAll,
            text: 'Resume',
          ),
          NotificationButton(id: DownloadNotificationAction.stop, text: 'Stop'),
        ],
      );
      if (result is ServiceRequestFailure) {
        _lastUpdate = null;
        return false;
      }
      _lastUpdate = _clock();
      _lastText = text;
      return true;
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

  Future<bool> _push(String text, {required bool force}) async {
    if (text == _lastText) return true;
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
          unawaited(
            _synchronized(() async {
              await _push(pending, force: true);
            }),
          );
        }
      });
      // Debounced: the trailing-edge timer will push this text; the service
      // itself is running, so report success to the caller.
      return true;
    }
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pendingText = null;
    final result = await FlutterForegroundTask.updateService(
      notificationText: text,
      notificationIcon: notificationIcon,
    );
    if (result is! ServiceRequestFailure) {
      _lastUpdate = now;
      _lastText = text;
      return true;
    }
    return false;
  }

  /// Aggregate progress line shared by the notification and the UI header.
  static String describe(List<DownloadTask> tasks) {
    final runnable = tasks.where((task) => task.isRunnable).toList();
    if (runnable.isEmpty) return 'Idle';
    final downloading = runnable
        .where((task) => task.state == TaskState.downloading)
        .length;
    final queued = runnable.length - downloading;
    final total = runnable.fold<int>(
      0,
      (sum, task) => sum + task.totalSegments,
    );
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
