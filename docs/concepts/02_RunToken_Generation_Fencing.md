# Spec: RunToken Generation Fencing for Download Lifecycle

**ID:** CONCEPT-002
**Date:** 2026-10-22
**Novelty:** Novel application of distributed fencing tokens to mobile download lifecycle
**Status:** Production-proven (PaheBatcher Mobile, 136 tests green)

---

## 1. Problem

Download managers with pause/resume/cancel suffer from **stale run mutation**:
a paused run's async work continues briefly after pause, then completes and
overwrites the state of the resumed run. Symptoms:

- Task stuck in "downloading" forever (pause left `running=true`)
- Resume does nothing (old run holds admission)
- Duplicate output files (stale run publishes after new run)
- State flapping (old run's `_fail` overwrites new run's `queued`)

**Root cause:** No run identity. Multiple async generations share mutable
state without a way to distinguish "am I the current run?"

## 2. Solution

Every admitted run receives a **RunToken** with a monotonic generation
number. Before any state mutation, the run checks `isCurrent(token)`. A
stale run (generation mismatch) is fenced out — it cannot mutate state,
publish output, or clear a newer run's admission.

### Pattern Origin

This is a **fencing token** from distributed systems (Kleppmann 2016),
applied to single-process async lifecycle management. The generation
counter is the fencing token; the mutable runtime state is the shared
resource.

## 3. Data Model

```dart
class RunToken {
  final String taskId;
  final int generation;    // Monotonic fencing token
  final CancelToken cancel; // Cooperative cancellation
}

class Runtime {
  int generation = 0;
  CancelToken cancel;
  bool running = false;
  bool paused = false;
  bool cancelled = false;

  RunToken beginRun(String taskId) {
    generation++;
    cancel = CancelToken();
    running = true;
    return RunToken(taskId: taskId, generation: generation, cancel: cancel);
  }
}
```

## 4. Lifecycle Rules

### 4.1 Admission (Scheduler)

```
schedule() → _admitRunnable():
  for each queued task (sorted by queueSequence):
    if activeRuns >= maxParallel: break
    if runtime.running or runtime.paused: skip
    token = runtime.beginRun(taskId)
    unawaited(runTask(token))
```

### 4.2 Run Execution

```
runTask(token):
  try:
    if !isCurrent(token) or isStopped(token): return
    // ... do work, checking isCurrent before every mutation
  catch error:
    if isStopped(token) or !isCurrent(token): return
    failIfCurrent(token, error)
  finally:
    endRun(token)  // clears running if current, then schedule()
```

### 4.3 Pause

```
pause(taskId):
  runtime.paused = true
  runtime.cancel.cancel()      // Cooperative cancellation
  runtime.resolved = null       // Clear stale resolution
  setState(task, paused)
  schedule()
```

**Never route pause through `fail()`.** Pause is a controlled stop, not an
error.

### 4.4 Resume

```
resume(taskId):
  if runtime.running and task.state == queued: return
  runtime.paused = false
  runtime.cancelled = false
  setState(task, queued)
  schedule()
```

The scheduler waits for the old run to exit before admitting a new one.

### 4.5 Stale Run Fencing

```dart
bool isCurrent(RunToken token) {
  final runtime = _runtime[token.taskId];
  return runtime != null && runtime.generation == token.generation;
}
```

**Every mutation checks `isCurrent` first:**
- State transitions (`_setState`, `_failIfCurrent`)
- Store writes (`writeSegment`, `writeManifest`)
- Assembly (`_assemble` before rename/publish)
- Progress updates

## 5. Invariants

| ID | Invariant |
| :--- | :--- |
| INV-S1 | At most one runner active per taskId |
| INV-S3 | Active runners ≤ maxParallel (paused-unwinding counts) |
| INV-S5 | Pause releases/fences promptly; resume starts exactly one new run |
| INV-S12 | Stale run cannot emit state, publish, or delete another run's output |

## 6. Edge Cases

| Case | Handling |
| :--- | :--- |
| Pause during resolution | Cancel token + clear `resolved`/`resolving` |
| Pause during segment fetch | Worker checks `_isStopped` and exits |
| Pause during assembly | Token fence before rename/publish |
| Resume before old run exits | Scheduler waits; old run exits then new run starts |
| Cancel during run | Remove runtime synchronously (fence), delete store |
| Delete during assembly | Fence + drain store writes + delete directory |
| Rapid pause/resume × 20 | Generation check prevents duplicate runners |

## 7. Use Cases Beyond This App

1. **Any async task manager** with pause/resume/cancel (download managers, upload queues, video encoders)
2. **Background job processors** (Bull, Sidekiq) with stale job fencing
3. **WebSocket connection managers** with reconnect lifecycle
4. **State machines** with concurrent transitions (game engines, IoT)
5. **Database connection pools** with stale connection fencing

## 8. Test Patterns

```dart
// D-01: Queue refill after completion
test('queue refills after completion', () {
  // 5 tasks, maxParallel=2
  // Gate first two; release one; assert third starts
});

// D-03: Pause/resume
test('pause and resume completes', () {
  // Enqueue → wait downloading → pause → wait paused
  // Release hold → resume → wait completed
});

// D-04: Stale run fencing
test('stale run cannot emit after new generation', () {
  // Gate run after segment 1
  // Pause, resume, gate new run
  // Release old run
  // Assert old generation cannot overwrite
});
```

## 9. References

- Kleppmann, "How to do distributed locking" (2016)
- Wikipedia: "Fencing (computing)"
- Herlihy & Wing, "Linearizability" (1990)
- PaheBatcher implementation: `lib/data/repositories/download_repository.dart`
