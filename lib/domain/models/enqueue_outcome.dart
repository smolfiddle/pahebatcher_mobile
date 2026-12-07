import 'download_task.dart';

/// Outcome of one `DownloadRepository.enqueue` call (decision D2, defect
/// D-18). Lives in the domain layer: it is a value type crossing the
/// presentation boundary, and presentation must not depend on the concrete
/// data-layer file to name it (swarm A4-10).
enum EnqueueStatus {
  /// A new task was created and queued.
  queued,

  /// A non-terminal task for the same content already exists.
  alreadyPresent,

  /// A failed task was reset to queued and will download again.
  reactivated,
}

class EnqueueOutcome {
  const EnqueueOutcome({
    required this.task,
    required this.status,
    this.message,
  });

  final DownloadTask task;
  final EnqueueStatus status;

  /// Human-readable detail, e.g. `already downloaded at 1080p`.
  final String? message;
}
