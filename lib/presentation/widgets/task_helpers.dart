import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/download_task.dart';
import '../providers/download_providers.dart';

String taskStateLabel(TaskState state) {
  switch (state) {
    case TaskState.queued:
      return 'Queued';
    case TaskState.resolving:
      return 'Resolving stream';
    case TaskState.downloading:
      return 'Downloading';
    case TaskState.assembling:
      return 'Assembling';
    case TaskState.completed:
      return 'Completed';
    case TaskState.paused:
      return 'Paused';
    case TaskState.failed:
      return 'Failed';
    case TaskState.cancelled:
      return 'Cancelled';
  }
}

/// Opens a downloaded file in the external player. Returns whether the
/// player actually opened, so callers can auto-mark the episode watched
/// on success (2026-12-10) — a failed open marks nothing.
Future<bool> playDownloadedFile(
  BuildContext context,
  WidgetRef ref,
  String path,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final result = await ref.read(externalPlayerProvider).openFile(path);
  if (!result.ok && context.mounted) {
    messenger.showSnackBar(
      SnackBar(content: Text('Player: ${result.message ?? 'unavailable'}')),
    );
  }
  return result.ok;
}
