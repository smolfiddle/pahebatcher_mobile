import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/download_task.dart';
import '../../domain/title_key.dart';
import '../providers/download_providers.dart';

/// Re-queues failed episodes for one series once when its page opens.
///
/// This is the page-level companion to the repository's per-task auto-retry:
/// if a task exhausted its three automatic attempts while the user was away,
/// opening the series or the local downloads page gives it one fresh run
/// instead of making the user hunt for the Retry button. It never releases a
/// queue-wide manual pause and never loops while the page stays open.
class AutoRetryFailed extends ConsumerStatefulWidget {
  const AutoRetryFailed({super.key, required this.animeTitle});

  final String animeTitle;

  @override
  ConsumerState<AutoRetryFailed> createState() => _AutoRetryFailedState();
}

class _AutoRetryFailedState extends ConsumerState<AutoRetryFailed> {
  bool _ran = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    if (_ran || !mounted) return;
    _ran = true;
    try {
      final repository = await ref.read(downloadRepositoryProvider.future);
      if (repository.queuePaused) return;
      final key = normalizeTitleKey(widget.animeTitle);
      final failed = repository.tasks
          .where(
            (task) =>
                task.state == TaskState.failed &&
                normalizeTitleKey(task.animeTitle) == key,
          )
          .map((task) => task.taskId)
          .toList();
      if (failed.isEmpty || !mounted) return;
      await repository.retryMany(failed);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failed.length == 1
                ? 'Retrying failed episode automatically'
                : 'Retrying ${failed.length} failed episodes automatically',
          ),
        ),
      );
    } catch (_) {
      // Auto-recovery is best effort; the manual Retry actions remain.
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
