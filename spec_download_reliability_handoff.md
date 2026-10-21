# PaheBatcher Mobile — Download Reliability and Whole-App Hardening

**Handoff specification for the next implementation model**

| Field | Value |
| :--- | :--- |
| Document ID | PBM-HANDOFF-001 |
| Version | 1.0 |
| Date | 2026-10-21 |
| Status | Implemented (P3.6, 2026-10-21) |
| Parent contract | `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended) |
| Repository | `flutter_pahebatcher` |
| Target | Android 14+, Flutter/Dart, arm64 device |
| Audience | Implementation model with a large context window |
| Authority | This document is a delta spec. The parent spec remains authoritative unless this document records an explicit, dated amendment. |

---

## 0. How to use this document

Read, in this order:

1. `AGENTS.md`
2. `spec_flutter_pahebatcher.md`
3. This document
4. The source files named in section 2.3
5. The tests named in section 8

This is not a greenfield rewrite. The build is working and has evidence. The
job is to make the download subsystem correct under concurrency, then harden
the surrounding code without breaking the accepted P3/P3.5 behaviour.

The mandate is deliberately open-ended. Section 6 authorizes adjacent fixes,
refactoring, profiling, and optimisation. It also defines stop rules so the work
does not become an unmeasured rewrite. Mandatory work is labelled P0 and P1.
Exploratory work is labelled P2 and must be evidence-driven.

Normative words: **MUST**, **SHALL**, **SHOULD**, **MAY**.

---

## 1. Executive summary

The current download repository has five user-visible failures:

1. Parallel episode downloads stop after the first wave.
2. A completed episode can be queued and downloaded again.
3. Pause/resume can leave a task permanently stuck.
4. The queue does not reliably advance to the next episode.
5. Batch download reports counts that do not match what was actually queued.

The common cause is that lifecycle ownership is split between `enqueue`,
`pause`, `resume`, `_pump`, `_runTask`, `_fail`, and `_running`. There is no
single scheduler, no run generation, and no refill after a terminal transition.
A task can therefore hold `running = true` while no future is running, or an old
run can mutate state after a new run has started.

The required direction is:

- one scheduler that owns admission and refill;
- one run object per task generation;
- one idempotent task identity per episode and audio variant;
- serialized, monotonic persistence;
- a global fetch budget that actually matches the transport;
- regression tests that force every interleaving.

The secondary direction is broad hardening: manifest and registry consistency,
playlist drift detection, memory-safe assembly, retry ownership, notification
lifecycle, batch UI truthfulness, diagnostics, and performance.

---

## 2. Baseline snapshot

### 2.1 Verified baseline

Verified in this worktree on 2026-10-21:

```text
flutter analyze
No issues found! (ran in 12.3s)

flutter test --concurrency=1
+122: All tests passed!
```

Current branch: `master`.

Latest commits:

```text
e4d827b docs(p3.5): add evidence and phase record
15dac89 feat(downloads): group tasks by series
44100bf feat(watchlist): add manual watchlist persistence
```

The worktree currently contains uncommitted documentation changes only:

```text
M AGENTS.md
M README.md
M docs/P3_5_EVIDENCE.md
M docs/P3_EVIDENCE.md
M spec_flutter_pahebatcher.md
```

No implementation file is modified at the start of this handoff.

There is no git remote configured. Commit locally at stage completion. Do not
push, tag, or release unless the human explicitly asks.

Device used for acceptance: TECNO KL6, Android 14, arm64, serial
`13283374B9002890`, package `com.pahebatcher.pahebatcher`.

### 2.2 Runtime architecture as built

- Download orchestration and segment fetching run on the main isolate.
- `flutter_foreground_task` runs a keep-alive `dataSync` service with a no-op
  handler and an aggregate notification. The service does not own the engine.
- Site requests and media requests go through a hidden WebView transport.
  Navigation and ordinary site fetches are serialized. Media fetches have a
  hard-coded global cap of eight (`_mediaConcurrency = 8`).
- `DefaultDownloadRepository` owns task state, scheduling attempts, segment
  progress, assembly, publishing, and persistence.
- `SegmentStore` owns atomic segment writes and the per-task manifest.
- `TaskRegistry` persists the task list as one JSON file.
- Completed episodes are published to `Download/PaheBatcher/<series>/` through
  MediaStore on Android 10+; a configured `outputDir` keeps app-private files.
- External streaming uses a tokenized loopback HLS proxy plus an mpv intent and
  a native `mediaPlayback` foreground service.
- In-app playback and watchlist reconciliation are not implemented and remain
  P4/P5 work.

### 2.3 Files to read first

Core problem area:

- `lib/data/repositories/download_repository.dart`
- `lib/data/download/hls_engine.dart`
- `lib/data/storage/segment_store.dart`
- `lib/data/storage/task_registry.dart`
- `lib/domain/models/download_task.dart`
- `lib/domain/models/anime.dart`
- `lib/domain/models/stream_info.dart`
- `lib/domain/models/app_config.dart`

Callers and UI:

- `lib/presentation/providers/download_providers.dart`
- `lib/presentation/screens/anime_detail_screen.dart`
- `lib/presentation/screens/downloads_screen.dart`
- `lib/presentation/screens/settings_screen.dart`
- `lib/services/download_notification_service.dart`
- `lib/services/download_destination.dart`

Network and streaming:

- `lib/data/http/pahe_http_client.dart`
- `lib/data/http/webview_fetch_transport.dart`
- `lib/data/http/pahe_transport.dart`
- `lib/data/repositories/animepahe_repository.dart`
- `lib/services/hls_proxy.dart`
- `lib/services/external_player.dart`
- `lib/services/stream_keep_alive.dart`

Tests and fixtures:

- `test/data/download_repository_test.dart`
- `test/data/segment_store_test.dart`
- `test/presentation/anime_detail_state_test.dart`
- `test/presentation/downloads_grouping_test.dart`
- `test/presentation/app_shell_test.dart`
- `test/services/download_notification_service_test.dart`

Upstream reference:

- `/home/jjjarder/Desktop/PROJECT_with_deps/pahebatcher/build/lib/pahebatcher/downloader.py`

### 2.4 Code map and current line anchors

Line anchors are for orientation only. Re-read the files; do not patch by line
number alone.

| File | Key symbols | Current role |
| :--- | :--- | :--- |
| `download_repository.dart:166` | `enqueue` | Creates tasks and the runtime map. Dedupe is wrong. |
| `download_repository.dart:206` | `pause` | Sets paused, cancels, emits paused. |
| `download_repository.dart:222` | `resume` | Reuses or recreates runtime, queues, pumps. |
| `download_repository.dart:243` | `cancel` | Removes task and store. |
| `download_repository.dart:260` | `delete` | Deletes task and output. |
| `download_repository.dart:289` | `restore` | Loads persisted tasks; demotes resumable states. |
| `download_repository.dart:326` | `_activeCount` | Counts `running && !paused`. |
| `download_repository.dart:330` | `_pump` | Admits queued tasks. No refill path. |
| `download_repository.dart:356` | `_prefetchResolutions` | Resolves ahead of download slots. |
| `download_repository.dart:379` | `_ensureResolution` | Shares or starts resolution. |
| `download_repository.dart:399` | `_runTask` | The entire task lifecycle in one method. |
| `download_repository.dart:525` | `_downloadSegments` | Per-episode worker pool over pending indices. |
| `download_repository.dart:587` | `_downloadSegment` | Segment retry loop. |
| `download_repository.dart:631` | `_assemble` | Reads all segments into memory, remuxes, writes, publishes. |
| `download_repository.dart:715` | `_fail` | Removes runtime and marks failed, or paused if paused. |
| `download_repository.dart:776` | `_Runtime` | Mutable flags with no generation identity. |
| `segment_store.dart:141` | `writeManifest` | Unique temp name, but no lost-update protection. |
| `segment_store.dart:182` | `missingOrCorrupt` | Full checksum scan on the calling isolate. |
| `task_registry.dart:32` | `save` | Atomic per call, but calls are not serialized. |
| `anime_detail_screen.dart:51` | `_queueSelected` | Counts task IDs, not outcomes. |
| `anime_detail_screen.dart:431` | `_showEpisodeActions` | Always offers Download, even when completed. |
| `anime_detail_screen.dart:559` | `_enqueueEpisode` | Single-episode enqueue path. |
| `anime_detail_screen.dart:624` | `_DownloadAction` | Badge/action state. Failed state is not handled well. |
| `anime_detail_screen.dart:757` | `_queueMany` | Batch path. Counts task IDs, not outcomes. |
| `webview_fetch_transport.dart:30` | `_mediaConcurrency` | Hard global cap of eight. |
| `webview_fetch_transport.dart:160` | `_withMediaSlot` | FIFO waiting, no per-task fairness. |
| `hls_proxy.dart:139` | `_handle` | Fetches whole segments before range slicing. |

### 2.5 Accepted behaviour that must not regress

The following is already accepted and device-verified:

- Atomic segment writes and checksum-validated resume.
- AES-128 decryption.
- Pause, resume, cancel, retry, delete.
- Per-episode SUB/DUB selection.
- Download-all and range download.
- Completed files published to `Download/PaheBatcher/<series>/` with a poster.
- Grouped Downloads tab with collapse state.
- External playback and mpv-only streaming.
- Manual watchlist add/remove.
- Settings persistence and config substitution.
- Zero analyzer issues and a green full suite.

Do not change the public output folder shape, MediaStore replacement behaviour,
or the manual watchlist contract without a dated spec amendment and human
approval.

### 2.6 Current implementation facts that matter

- `enqueue` deduplicates only tasks where `!task.isTerminal`. Completed, failed,
  and cancelled tasks are excluded, so a completed episode creates a second
  task. `isTerminal` includes completed, cancelled, and failed.
- Deduplication compares `episodeSessionId`, `audio`, and `qualityLabel`.
  `episodeSessionId` may differ between SUB and DUB sessions for the same
  episode, so the UI index uses `animeSessionId + episodeNumber + audio`
  instead. Those two identities are inconsistent.
- `_pump` sets `runtime.running = true` before starting `_runTask`. It never
  clears the flag in `_runTask`'s early returns and never calls `_pump` after a
  task completes or fails.
- `_fail` removes the runtime. It does not pump. A paused failure path marks
  the task paused and also removes the runtime.
- `pause` cancels the token and sets paused. It does not wait for the old run to
  quiesce. `resume` reuses the runtime and sets a new token, but a stale
  `running = true` or a stale `resolving` future can block the new run.
- Segment workers share the mutable `SegmentManifest` map and call
  `writeManifest` concurrently. Each call is atomic, but a later write can
  contain an older snapshot and erase a segment record.
- `TaskRegistry.save` is atomic per call. Concurrent calls can complete out of
  order and overwrite a newer task list with an older snapshot.
- `_assemble` calls `readAllSegments`, converts to `Uint8List`, runs
  `remuxTsToMp4`, then writes the MP4. Peak memory can approach three copies of
  the episode.
- `HlsPlan` has no playlist fingerprint. A resumed task can reuse segments from
  a different media playlist if the segment count happens to match.
- `StreamInfo.ttl` is never set by `DefaultAnimePaheRepository`; cached
  resolutions can be used long after the CDN URL expires.
- `WebViewFetchTransport` caps all media requests at eight, while effective
  per-episode concurrency can be `maxParallel * hlsWorkers` (default 2 * 8 = 16,
  ceiling 8 * 16 = 128).
- `PaheHttpClient` retries media requests (default five attempts), and
  `_downloadSegment` retries again (five attempts). The effective worst case is
  twenty-five attempts per segment, with two backoff policies.
- `DownloadNotificationService` is kept alive while any task is non-terminal.
  A queue of only paused tasks therefore keeps a foreground service running.
- `_updateProgress` emits the full task list after every segment. The Downloads
  UI rebuilds grouped lists on every emission.

---

## 3. Defect register

Each defect has a stable ID. Tests and commits SHOULD reference it.

### D-01 — Queue does not refill after completion

**Severity:** critical.

**Symptom:** with `maxParallel` greater than one, the first wave of episodes
completes and the remaining queued episodes never start. The queue appears stuck
until the user pauses/resumes or enqueues another task.

**Current path:** `_runTask` success removes the runtime and persists, but never
calls `_pump`. `_fail` also removes the runtime and never calls `_pump`.

**Required fix:** every terminal transition, and every pause/cancel/delete that
frees a slot, MUST schedule a refill after state is durable. Refill MUST be
idempotent and non-reentrant.

**Tests:** queue five tasks with `maxParallel = 2`; gate the first two; release
one; assert task three starts before task one's output publish finishes; release
all; assert all complete. Repeat with failure and cancel instead of success.

### D-02 — Completed and failed episodes are not deduplicated

**Severity:** high.

**Symptom:** downloading an episode that already exists creates a second task
and downloads the same content again. Batch download queues every episode,
including completed ones. A failed task can also spawn a duplicate.

**Current path:** `enqueue` excludes terminal tasks. The detail action sheet
always offers Download, even for a completed episode. Batch paths call
`enqueue` for every release.

**Required fix:** define one content key and make `enqueue` idempotent. The
recommended key is `animeSessionId + episodeNumber + audio`. See decision D1 for
quality changes.

**Tests:** enqueue the same release twice; assert the same task ID and one
download. Complete it, enqueue again from the action sheet and from batch; assert
no second task and no network resolution. Enqueue a failed task; assert it is
reused/reactivated, not duplicated.

### D-03 — Pause/resume can leave `running = true` forever

**Severity:** critical.

**Symptom:** pause then resume does nothing. The UI shows queued or paused, but
no download starts. Pausing near the end of an episode is the most reliable
reproduction.

**Current path:** `_runTask` returns early at several checks after pause
(`:408`, `:418`, `:463`, `:468`) without clearing `runtime.running`. The
pause path can reach `_fail`, which removes the runtime, but the assembly and
remux paths return directly. `_activeCount` ignores paused runtimes, while
`_pump` refuses to start a runtime whose `running` flag is still true.

**Required fix:** a run MUST clear its own admission state in a `finally`.
`running` MUST be generation-scoped so an old run cannot clear a new run. Pause
MUST NOT depend on `_fail` to release the runtime.

**Tests:** pause during resolution, during segment fetch, and during assembly.
Resume each. Assert exactly one new run starts and the task completes. Run the
pause/resume sequence twenty times with gates and no arbitrary sleeps.

### D-04 — Old run can mutate state after a new run starts

**Severity:** critical.

**Symptom:** rapid pause/resume, cancel/re-enqueue, or retry can cause duplicate
segment writes, a stale failure, a stale completion, or a second runner.

**Current path:** `_Runtime` has mutable `cancel`, `running`, `paused`, and
`resolved` fields but no run identity. `resume` replaces the cancel token.
`_runTask` keeps a reference to the runtime, not to a specific run. `_running`
is keyed only by task ID.

**Required fix:** every run gets a monotonic generation token. State transitions
and persistence MUST verify the token is current. A stale run MUST be unable to
emit a terminal state, remove a newer runtime, delete a newer store, or publish
an output.

**Tests:** gate a run after segment 1; pause, resume, gate the new run, then
release the old run. Assert the old generation cannot overwrite the new task,
and only one output is published.

### D-05 — Parallelism is bounded by accident, not by a scheduler

**Severity:** high.

**Symptom:** two episodes may start, but they do not make progress fairly.
One episode can occupy every media slot. Increasing `maxParallel` does not
reliably increase throughput.

**Current path:** `_pump` starts up to `maxParallel` runs, but each run creates
`hlsWorkers` segment workers. The WebView transport has a global cap of eight.
Admission is first-come, first-served, and one task can enqueue all eight
segment fetches.

**Required fix:** separate episode admission from segment admission. Enforce a
global media budget and a fair per-task share. The effective segment concurrency
MUST be `min(configured, global budget)` and SHOULD not let one active task
starve another. Document the default policy.

**Tests:** with `maxParallel = 2` and `hlsWorkers = 8`, assert at least two
episodes have in-flight requests while both are active and no more than the
global cap is in flight. With `maxParallel = 1`, assert the single episode can
use the full cap.

### D-06 — Sequence order is not durable

**Severity:** medium.

**Symptom:** episodes start in an unexpected order, especially when a batch is
queued in one UI frame. The sequence can appear to stop after one episode.

**Current path:** `_pump` sorts by `createdAt`. Batch enqueue calls happen in a
tight loop, so timestamps can tie. `createdAt` is also used for list ordering.
There is no ordinal or stable tie-breaker.

**Required fix:** assign a monotonic queue sequence at enqueue. Sort runnable
tasks by `(queueSequence, createdAt, taskId)`. For `maxParallel = 1`, starts and
completions MUST follow that order. For `maxParallel > 1`, admissions follow the
order; completions may be out of order.

**Tests:** enqueue ten releases in one microtask with a fake clock; assert start
order. Delete the first, re-enqueue it; assert it goes to the back. Restore from
disk; assert the order survives.

### D-07 — Manifest writes can lose segment records

**Severity:** critical for resume correctness.

**Symptom:** a segment file exists but the manifest no longer records it. Resume
re-downloads it. In the worst case, progress regresses and a completed task
fails validation. This is intermittent because it depends on worker timing.

**Current path:** all workers mutate one `SegmentManifest.segments` map and
await `store.writeManifest(manifest)`. `writeManifest` creates a unique temp
file, but it does not serialize snapshots. A write that encoded an older map can
rename over a newer write.

**Required fix:** serialize manifest updates per task and snapshot the map
synchronously before any await. Prefer an append-only segment journal with
periodic compaction; at minimum, use a single writer queue and immutable
snapshots. A segment record MUST NOT be lost once its data file is durable.

**Tests:** use two workers and a controlled write barrier. Complete segment 1,
hold its manifest write, complete segment 2, release both. Assert the final
manifest contains both records. Add a kill/restart simulation.

### D-08 — Task registry writes can lose terminal state

**Severity:** critical for restart correctness.

**Symptom:** a completed task reappears as downloading or queued after a
restart because an older snapshot overwrote the newer list.

**Current path:** `_persist()` calls `TaskRegistry.save(tasks)` without
serialization. Two task transitions can overlap; the older snapshot can finish
last.

**Required fix:** serialize persistence through a single writer. Capture the
snapshot in call order and coalesce redundant saves. A successful completion or
failure MUST await durable persistence before it is emitted to listeners.
Validate the loaded task list on restore and ignore or repair impossible states.

**Tests:** block the first save, cause a second transition, release the first,
then reload. Assert the terminal state wins. Add a registry schema version.

### D-09 — Playlist drift can reuse wrong segments

**Severity:** critical for resume correctness.

**Symptom:** after a pause, the CDN returns a new media playlist. If the segment
count matches, old segment files are treated as valid. The assembled MP4 can be
corrupt or contain the wrong episode.

**Current path:** `_runTask` reads an existing manifest, compares only
`totalSegments`, and reinitializes on mismatch without clearing old segment
files. There is no playlist identity or media-sequence check.

**Required fix:** persist a stable playlist fingerprint (media sequence, segment
count, normalized segment paths, key path, selected variant). On resume, resolve
a fresh plan and compare. If the fingerprint differs, reset the task store and
start the segment set again. Do not silently mix generations.

**Tests:** resume with a playlist whose segment URLs or media sequence changed
while the count stays the same. Assert old segments are invalidated and the new
segments are fetched. Add a test for an expiring query token that must not
trigger a reset.

### D-10 — Cached stream resolution outlives its usefulness

**Severity:** high.

**Symptom:** resume after a long pause fails repeatedly with 403/timeouts even
though a fresh resolution would work. Prefetch work can also remain attached to
a paused runtime.

**Current path:** `runtime.resolved` is reused indefinitely. `StreamInfo.ttl` is
always null. `_prefetchResolutions` stores a future on the runtime, and pause
cancels it but does not always clear it. A new run can await the old failed
future.

**Required fix:** assign a resolution TTL and invalidate on auth/expiry errors.
Clear stale resolution state on pause/cancel. A new generation MUST NOT reuse a
future or stream from an older generation without an explicit validity check.

**Tests:** fake a resolution that expires; pause past the TTL; resume; assert
re-resolution. Simulate a 403 on the first segment; assert one forced
re-resolution and a bounded retry, not a retry storm.

### D-11 — Cancel/delete during assembly can still write output

**Severity:** high.

**Symptom:** deleting a downloading task near the end can leave an MP4 or a
MediaStore entry behind. Cancelling during remux does not stop the isolate.

**Current path:** `_assemble` does not check cancellation between remux, file
write, rename, and publish. `delete` removes the task and store, but the
assembly path can continue using the removed store and publish a file.

**Required fix:** pass the run token into assembly and check it before every
durable action. If a run is stale, delete its temp output and do not publish.
Cancellation during a non-cancellable remux is allowed to finish the remux, but
it MUST NOT publish or mark the task complete. Delete MUST wait for or fence the
old run before returning.

**Tests:** gate remux; delete the task; release remux; assert no output file and
no publish call. Gate publish; cancel; assert cleanup.

### D-12 — Output names can collide

**Severity:** medium.

**Symptom:** two series with the same sanitized title, or two qualities of the
same episode, can overwrite each other in the library or MediaStore.

**Current path:** output is `<sanitized anime title>/E### - AUDIO.mp4` with no
session or quality component. MediaStore replacement is intentional for repeat
publishes.

**Required fix:** make output ownership explicit. Either enforce one task per
`(anime, episode, audio)` and block quality changes, or include a stable short
session identifier in the path/name. Persist the chosen output path. Never
silently replace a file owned by a different task.

**Tests:** two anime with the same title and episode number; assert distinct
outputs or a documented rejection. Change quality for a completed episode;
assert the chosen decision is enforced.

### D-13 — Restore trusts `completed` without checking the file

**Severity:** high.

**Symptom:** after manual file deletion, a task still shows completed with a
check icon but cannot play. The UI offers no repair.

**Current path:** `restore` copies persisted state. It does not check
`outputPath`, MediaStore existence, or the task store. It does not reconcile
duplicate tasks.

**Required fix:** validate completed outputs on restore. If the output is
missing, mark the task failed or paused with an actionable error, or remove it
according to a documented policy. Consolidate duplicate legacy tasks by the new
content key, preferring completed and newest.

**Tests:** persist a completed task with no file; restore; assert not playable
and an actionable state. Persist two tasks for the same episode; restore; assert
one canonical task.

### D-14 — Paused-only queues keep the foreground service alive

**Severity:** medium.

**Symptom:** after pausing all downloads, the persistent notification remains
and the service keeps running.

**Current path:** the provider starts the service while any task is
non-terminal; paused is non-terminal. `_maybeStopService` is only called on
success.

**Required fix:** service lifetime follows runnable work, not merely
non-terminal state. Keep it while any task is resolving, downloading, or
assembling, and while queued work can start. Stop it when only paused, failed,
or completed tasks remain. Resume restarts it.

**Tests:** pause all; assert stop. Resume one; assert start. Complete the last;
assert stop. Fail the last; assert stop.

### D-15 — Retry policy is layered and not cancellable

**Severity:** high.

**Symptom:** a bad segment can take minutes to fail, ignoring pause. The
`autoRetry` setting does not fully disable retries.

**Current path:** `PaheHttpClient` defaults to five attempts. `_downloadSegment`
adds five more. `_sleep` is not cancellable. 403 is converted to a challenge
exception, but other terminal errors still traverse both layers.

**Required fix:** one retry owner for segment data. `autoRetry = false` MUST
disable automatic retries at both layers. Retry delays MUST be cancellable by
pause/cancel. Do not retry non-retryable parse or auth errors.

**Tests:** fail a segment; count requests and delays with a fake clock. Assert
the configured attempt count. Pause during backoff; assert prompt exit. Disable
auto-retry; assert one attempt.

### D-16 — Progress updates rebuild too much UI

**Severity:** medium.

**Symptom:** many concurrent downloads cause jank and battery drain. The full
task list is rebuilt for every segment.

**Current path:** `_updateProgress` replaces the task in the map and emits the
full sorted list. Each widget watches the whole list.

**Required fix:** throttle progress emissions (for example 4 Hz), keep task
identity stable, and let widgets select the task or group they render. Do not
rebuild every group for one task's segment.

**Tests:** emit many progress updates; assert one UI notification per throttle
window. Add a widget test that a completed sibling does not rebuild.

### D-17 — Assembly memory can OOM

**Severity:** high.

**Symptom:** large episodes or low-memory devices can crash during assembly.

**Current path:** `readAllSegments` allocates a builder, returns a list,
`Uint8List.fromList` copies it, `remuxTsToMp4` builds another buffer, and then
the MP4 is written. The isolate also holds its input and output.

**Required fix:** use a file-based or streaming assembly path where possible.
At minimum, remove the redundant copy, run remux in a worker isolate, and free
references before publishing. Measure peak RSS on a representative episode.

**Tests:** a large synthetic segment set; assert the output and record peak
memory. A 24-minute episode SHOULD assemble without OOM on the TECNO device.

### D-18 — Batch UI lies about outcomes

**Severity:** medium.

**Symptom:** “Queued 12 episodes” can mean twelve existing task IDs, zero new
downloads, or a mix of completed and active tasks. Users cannot tell what
happened.

**Current path:** `_queueSelected` and `_queueMany` count unique task IDs
returned by `enqueue`. Existing tasks return the same ID. Completed tasks create
new IDs under current behaviour.

**Required fix:** return an explicit enqueue outcome and show
`queued / already present / reactivated / skipped`. Do not select completed
episodes as queueable in batch UI. Make the single-episode action aware of
completed, failed, paused, and active states.

**Tests:** widget tests for all-completed, mixed, all-new, and failed batches.
Assert the message and the task count.

---

## 4. Invariants

These invariants are normative. Add assertions and tests for them.

| ID | Invariant |
| :--- | :--- |
| INV-S1 | At most one runner is active for a `taskId`. |
| INV-S2 | Every runnable queued task eventually starts, unless the user pauses, cancels, deletes it, or the app is disposed. |
| INV-S3 | The number of active runners never exceeds `maxParallel`. A paused run that is still unwinding counts against the cap until it exits. |
| INV-S4 | Admission order follows `(queueSequence, createdAt, taskId)`. With `maxParallel = 1`, completion order follows admission order. |
| INV-S5 | Pause releases or fences the run promptly; an in-flight non-cancellable remux may finish, but MUST NOT publish. Resume starts exactly one new run after the prior run is no longer current. |
| INV-S6 | A terminal task does not change state except through explicit delete, retry, or re-enqueue. |
| INV-S7 | At most one non-cancelled task exists for a content key. |
| INV-S8 | Persistence never replaces a newer task snapshot with an older one. |
| INV-S9 | A segment record is durable before it is eligible for resume, and concurrent segment completions cannot remove each other's records. |
| INV-S10 | A resume never mixes segments from a different playlist fingerprint. |
| INV-S11 | `completed` implies a non-zero playable output exists and is owned by the task. |
| INV-S12 | A stale run cannot emit state, publish, or delete another run's output. |
| INV-S13 | The global in-flight media request count never exceeds the transport budget. |
| INV-S14 | The foreground download service runs only while runnable download work exists. |
| INV-S15 | A task's persisted order and content key survive restart. |

---

## 5. Target design

### 5.1 Component split

The current 786-line repository mixes five responsibilities. Split it without
changing external behaviour:

1. **DownloadRepository (facade)** — public API, task lookup, streams, restore.
2. **DownloadScheduler** — queue, admission, max-parallel, refill, sequence.
3. **TaskRunner** — one generation of resolve, download, assemble, publish.
4. **TaskStateStore** — serialized task persistence and restore reconciliation.
5. **SegmentDownloader** — per-task pending set, worker pool, manifest updates,
   retry policy.
6. **Assembler** — remux, output naming, publish, cleanup.

Dependency direction: facade → scheduler/runner → store/engine. The UI keeps
depending on the facade. Do not move the engine into another isolate as part of
this work unless measurements prove it is required.

### 5.2 State machine

Use explicit transitions. Every transition validates its source state and run
generation.

```text
queued
  -> resolving        (scheduler admits)
  -> paused           (user pause)
  -> cancelled        (cancel)

resolving
  -> downloading      (plan ready)
  -> paused           (user pause)
  -> failed           (resolve error)
  -> cancelled        (cancel)

downloading
  -> assembling       (all segments durable)
  -> paused           (user pause)
  -> failed           (segment/network error)
  -> cancelled        (cancel)

assembling
  -> completed        (publish durable)
  -> paused           (user pause; do not publish)
  -> failed           (remux/storage/publish error)
  -> cancelled        (cancel; do not publish)

paused
  -> queued           (resume)
  -> cancelled        (cancel)

failed
  -> queued           (retry/resume)
  -> cancelled        (cancel)

completed
  -> deleted          (delete)
```

`paused` is not terminal for resume, but it is not runnable. `cancelled` is
terminal and is removed from the task list. `failed` is terminal until an
explicit retry.

### 5.3 Scheduler rules

The scheduler is the only component that starts runs.

- It owns a `runnable` view sorted by queue sequence.
- It computes active capacity from admitted runners, including paused runners
  that have not yet quiesced.
- It starts a run only when `active < maxParallel`, the runtime is not paused,
  the runtime is not already running, and the task state is `queued`.
- It is re-entrant-safe: `schedule()` may be called from `enqueue`, `resume`,
  `pause`, `cancel`, `delete`, a run's `finally`, and restore. It MUST coalesce
  calls into one microtask and MUST NOT start a runner synchronously inside a
  state transition.
- It calls `_prefetchResolutions` only for queued tasks that can be admitted
  soon. Prefetch MUST be bounded by `resolveAhead` and MUST be cancelled with the
  task generation.
- It does not hold a lock across an `await`. Use a boolean `_scheduling` and a
  `_scheduleAgain` flag if needed.

### 5.4 Runner rules

Each admission creates a `RunToken`:

```dart
class RunToken {
  final String taskId;
  final int generation;
  final CancelToken cancel;
}
```

`TaskRunner.run(token)` MUST:

1. Check the token is current before every phase.
2. Use a `finally` that clears the runtime's running flag only if the token is
   still current, then asks the scheduler to refill.
3. Convert user pause into a controlled pause result, not a failed task.
4. Never call `_fail` for a pause.
5. Never publish or delete output after the token becomes stale.
6. Await durable state persistence before emitting a terminal state.
7. Clear resolution state on pause/cancel so a resume cannot await a dead
   future.

`pause(taskId)` SHOULD set `paused = true`, set the task state to paused, cancel
the token, and schedule. It SHOULD NOT remove the runtime. `resume(taskId)` SHOULD
increment the generation, create a new cancel token, clear stale resolution,
set the task state to queued, and schedule. A new run starts only after the old
run has exited the active set.

### 5.5 Persistence rules

- One writer queue per store. Snapshots are captured synchronously and written
  in call order.
- A save that has been superseded MAY be coalesced, but the last snapshot MUST
  contain every mutation that was already emitted.
- Terminal transitions await save before `_emit`.
- `TaskRegistry` gets a schema version and a restore validator.
- `SegmentStore.writeManifest` gets a per-task serialized writer. Snapshot the
  map before any async gap.
- A manifest record and its segment file are one logical unit. Write data first,
  fsync, rename, then record. If the record write fails, the segment is
  re-downloadable; do not report it as done.
- Consider an append-only journal for high segment counts. If implemented, a
  partial trailing line is ignored and compaction is atomic.

### 5.6 Segment integrity rules

- Persist a playlist fingerprint in the manifest.
- The fingerprint SHALL include media sequence, segment count, normalized
  segment paths, key path, and selected variant. It SHALL NOT include expiring
  query tokens.
- On resume, resolve a fresh plan before reusing any segment. If the fingerprint
  differs, delete all segment files and the old manifest for the task, then
  start clean.
- If the count differs, the same reset applies.
- Keep checksums for plaintext segment bytes.
- Validate all segments before assembly. A missing or corrupt segment is
  re-downloaded, not silently skipped.

### 5.7 Data model additions

Add fields conservatively, with `fromJson` defaults for old tasks:

```dart
class DownloadTask {
  final String? dedupeKey;       // animeSessionId:episodeNumber:audio
  final int? queueSequence;      // monotonic admission order
  final String? playlistHash;    // persisted plan fingerprint
  final int? runGeneration;      // diagnostics only
  // existing fields unchanged
}
```

Prefer a separate `DownloadTaskRecord` if the domain model should stay clean.
Do not use `episodeSessionId` as the content key. Use the same identity as
`episodeDownloadKey` in `download_providers.dart`.

### 5.8 Migration

- Old tasks without `dedupeKey` get one computed on load.
- Old tasks without `queueSequence` are ordered by `createdAt` and then task ID;
  assign sequences in that order.
- Old completed tasks are validated against their output. Missing outputs are
  not silently marked completed.
- Duplicate tasks for one key are consolidated according to decision D2.
- Keep the old JSON readable. Never drop a task because a new field is absent.

### 5.9 Scheduler pseudocode

```dart
void schedule() {
  if (_disposed) return;
  if (_scheduling) {
    _scheduleAgain = true;
    return;
  }
  _scheduling = true;
  scheduleMicrotask(() async {
    try {
      do {
        _scheduleAgain = false;
        await _admitRunnable();
      } while (_scheduleAgain);
    } finally {
      _scheduling = false;
    }
  });
}

Future<void> _admitRunnable() async {
  final settings = _settings();
  while (_activeRuns < settings.maxParallel) {
    final task = _nextRunnable();
    if (task == null) return;
    final runtime = _runtime[task.taskId];
    if (runtime == null || runtime.paused || runtime.running) return;
    final token = runtime.beginRun();
    final future = _runner.run(token);
    _track(task.taskId, token, future);
  }
}
```

`_track` installs a `whenComplete` that clears only when both task ID and
generation match, then calls `schedule()`. Do not use a bare `Future` identity
as the only guard.

---

## 6. Workstreams

### P0 — Mandatory correctness

#### WS-A: Scheduler ownership and refill

- Introduce `DownloadScheduler` (or equivalent) with sequence ordering.
- Move admission out of `_pump`; make all transitions call `schedule`.
- Add `finally` cleanup in `TaskRunner`.
- Count paused-but-unwinding runs against capacity.
- Add tests for success, failure, cancel, delete, pause, and restore refill.

**Exit:** D-01, D-03, D-04, D-06 fixed; no test uses a fixed delay to prove a start.

#### WS-B: Identity and deduplication

- Add `dedupeKey` and `queueSequence`.
- Implement idempotent `enqueue` with outcome metadata.
- Reuse completed tasks; reactivate failed/paused tasks according to D2.
- Reject or replace quality changes according to D1.
- Fix single-episode action states and batch outcomes.
- Fix batch UI counts and completed-row selection.

**Exit:** D-02, D-18 fixed; one task per content key; messages truthful.

#### WS-C: Pause, resume, cancel, delete

- Add `RunToken` and generation checks.
- Remove pause handling from `_fail`.
- Clear stale resolution/prefetch state.
- Fence assembly and publish.
- Make delete await old-run quiescence or fence it.
- Add pause/cancel tests during resolve, fetch, remux, and publish.

**Exit:** D-03, D-04, D-11 fixed; rapid toggling is safe.

#### WS-D: Persistence and restore

- Serialize `TaskRegistry` writes and validate on load.
- Serialize manifest writes with immutable snapshots.
- Add restore validation for completed outputs.
- Consolidate duplicate legacy tasks.
- Add registry schema version.

**Exit:** D-07, D-08, D-13 fixed; kill/restart tests pass.

#### WS-E: Playlist identity and stream expiry

- Add playlist fingerprint.
- Reset the store on drift.
- Add resolution TTL and forced refresh on auth/expiry.
- Make prefetch generation-aware.

**Exit:** D-09, D-10 fixed; no mixed-generation resume.

#### WS-F: Resource budget and retries

- Add a global media budget and fair per-task allocation.
- Ensure `maxParallel * hlsWorkers` cannot silently exceed it.
- Make one layer own segment retries.
- Make backoff cancellable.
- Make `autoRetry = false` authoritative.
- Add adaptive-concurrency hook (optional P1 implementation).

**Exit:** D-05, D-15 fixed; measured concurrency matches configuration.

#### WS-G: Notification and service lifecycle

- Stop the service when only paused/failed/completed tasks remain.
- Restart on resume.
- Keep aggregate notification text accurate.
- Consider notification actions in P1 (FR-10.2).

**Exit:** D-14 fixed; service receipts on device.

#### WS-H: Regression harness

- Extend `FakeAnimePahe` to return per-release playlists and gate resolution.
- Add request counters and active-request maximum to `FakeAdapter`.
- Parameterize `buildRepo` with `maxParallel`, `resolveAhead`, clock, random,
  and settings.
- Replace timing sleeps with completers.
- Add a helper to await a task state without hanging if it never arrives.

**Exit:** all new tests deterministic; no test depends on wall-clock sleeps for
correctness.

### P1 — High-value hardening

#### WS-I: Assembly memory and performance

- Remove redundant byte copies.
- Use the package's file-based remux or a worker isolate with explicit memory
  ownership.
- Measure peak RSS for a large synthetic episode and a real device episode.
- Add cancellation fences around the output write.
- Consider chunked remux only if measurements justify it.

**Exit:** D-17 improved with numbers; no regression in output playability.

#### WS-J: Storage, naming, MediaStore

- Enforce output ownership and collision policy (D-12).
- Add free-space preflight before queueing or assembly.
- Make publish/delete idempotent.
- Add orphan cleanup for task directories with no registry entry.
- Ensure poster publish is cached or deduplicated per series.

**Exit:** collision test passes; no orphan growth after a kill/restart cycle.

#### WS-K: Network and WebView resilience

- Add a bounded, fair media budget shared by all tasks.
- Cap or coalesce redundant retries.
- Clean up stale pending completers on timeout/cancel.
- Validate WebView init/navigation races.
- Add metrics for request count, latency, retries, and 403s (redacted).
- Keep Cloudflare cookie values out of logs.

**Exit:** no request storms; media concurrency is observable.

#### WS-L: Downloads UI and accessibility

- Show failed reason and a retry action.
- Add "retry failed", "pause all", "resume all" only if they fit the product.
- Make group summaries reflect real active counts.
- Keep collapse state stable across updates.
- Add semantics labels for progress and state.
- Avoid rebuilding every group on one task's progress (D-16).
- Add empty/error/loading copy consistent with the parent spec.

**Exit:** widget tests for each state; no jank in a many-task test.

#### WS-M: Refactoring and code quality

- Extract the scheduler, runner, store, and assembler.
- Remove mutable shared state where a token or immutable snapshot is clearer.
- Replace broad `catch (Object)` blocks with typed handling where possible.
- Remove `!` dereferences that can race with cancel/delete.
- Unify atomic file writes and temp naming.
- Inject clock, random, and sleep consistently.
- Keep public APIs stable unless the new outcome type is justified and all
  callers migrate.

**Exit:** analyzer clean; tests green; smaller units with focused tests.

#### WS-N: Observability and diagnostics

- Add structured logs with `taskId`, `generation`, phase, segment index, retry
  count, and elapsed time. Never log cookies or clearance values.
- Add a diagnostics view or a redacted debug bundle.
- Record scheduler transitions and admission decisions at debug level.
- Add counters for queued, active, completed, failed, and retried.

**Exit:** a failed download can be diagnosed from logs without reproducing it.

### P2 — Exploratory, evidence-driven

Do not start these until P0 is green and P1 is measured.

- fMP4/CMAF segment support (`#EXT-X-MAP`, `.m4s`, byte ranges).
- AES key rotation (`#EXT-X-KEY` changes within a playlist).
- SAMPLE-AES or DRM (likely out of scope; do not implement without legal and
  technical review).
- Streaming assembly that avoids holding the full episode in memory.
- Proxy range streaming without fetching the whole object first.
- Adaptive concurrency based on throughput, thermal state, or network type.
- MediaStore existence probing for recovery when the registry is lost.
- Optional in-app playback (P4) only if it directly unblocks download testing.
- Watchlist reconciliation (P5) only if the download fixes require its data
  model; do not scope-creep into P5.

Every P2 item needs a written problem statement, a measurement, a rollback plan,
and a dated spec amendment if it changes an accepted contract.

---

## 7. Decision gates

The next model MUST record a decision for each gate in the evidence document.
Recommended defaults are given; deviate only with evidence and a note.

### D1 — Completed episode with a different quality

**Recommended:** one task per `(animeSessionId, episodeNumber, audio)`.
`enqueue` returns the existing completed task and reports
`already downloaded at <quality>`. To change quality, the user deletes the
download first. This prevents duplicate files and silent replacement.

**Alternative:** allow replacement only with an explicit confirmation and an
atomic output swap. If chosen, add quality to the content key and prove old
output cleanup.

### D2 — Failed or paused task on enqueue

**Recommended:** reuse the task. A failed task is reactivated to `queued` with
cleared error and a new generation. A paused task is returned unchanged from a
batch (`already present`) but a direct single-episode retry resumes it. Batch
"download all" counts it as present, not newly queued. If this is too subtle,
reactivate failed and leave paused paused; document the UI copy.

**Alternative:** always return the existing task without changing state and let
the UI decide. Then every caller must handle the state explicitly.

### D3 — Queue order

**Recommended:** a persisted monotonic `queueSequence` assigned at creation.
A re-enqueued deleted task goes to the back. Restore preserves sequence.
`maxParallel = 1` is strict FIFO.

### D4 — Global media budget

**Recommended:** one global budget equal to the WebView transport cap (eight by
default). Allocate fairly across active tasks, with a per-task ceiling of
`hlsWorkers`. For `maxParallel = 2` and `hlsWorkers = 8`, allocate four each
while both are active; give unused capacity to the other task. Do not require
the user to compute the product.

### D5 — Retry ownership

**Recommended:** the segment downloader owns retries. Media byte requests use a
single-attempt HTTP policy or a policy explicitly supplied by the caller.
`autoRetry = false` disables all automatic retries. Challenge and parse errors
are not retried automatically.

### D6 — Service while paused

**Recommended:** stop the foreground service when no runnable work exists.
Paused tasks remain resumable and restart the service on resume. This avoids a
permanent notification without user-visible work.

### D7 — Output collision

**Recommended:** keep clean series/episode names for the common case, but
detect an existing file owned by a different task and append a stable short
session suffix. Persist the resolved output path. Never overwrite another
task's output silently.

### D8 — Playlist drift

**Recommended:** reset the task's segment store when the fingerprint changes.
Reliability beats preserving partial progress from a different playlist.

---

## 8. Test plan

### 8.1 Unit tests to add

Scheduler:

- Five tasks, `maxParallel = 2`, gated first two; release one; third starts.
- Success, failure, cancel, and delete each refill a slot.
- `maxParallel = 1` starts and completes in queue order.
- Ten tasks enqueued in one microtask preserve order.
- Pause frees a slot; resume starts exactly one run.
- Rapid pause/resume twenty times; no duplicate runner.
- Old generation cannot emit after new generation starts.
- Dispose waits for tracked runs and prefetches.

Dedupe:

- Same key, same audio: one task.
- Same episode, different audio: two tasks.
- Completed: no second download, no resolution.
- Failed: reactivated according to D2.
- Paused: reused according to D2.
- Different quality: decision D1 enforced.
- Cancelled: a new task is allowed.
- Batch outcomes: new, present, reactivated, skipped.

Persistence:

- Block first registry save, force a newer save, release; newer wins.
- Manifest writes from two workers cannot lose a record.
- Kill/restart preserves terminal states and sequence.
- Corrupt registry falls back safely.
- Completed output missing on restore is not silently completed.
- Duplicate legacy tasks consolidate.

Integrity:

- Playlist fingerprint match reuses segments.
- Fingerprint mismatch resets the store.
- Segment count mismatch resets.
- Expiring query token does not reset.
- Key URI change resets or re-fetches.
- Resume downloads only missing/corrupt segments.

Network/resources:

- `maxParallel * hlsWorkers` never exceeds global budget.
- Two episodes share the budget; one cannot monopolize all slots.
- `autoRetry = false` yields one attempt.
- Retry count matches policy, not the product of two layers.
- Pause during backoff exits promptly.
- 403 triggers one forced re-resolution, not a loop.

Assembly/cancel:

- Delete during remux produces no output and no publish.
- Cancel during publish cleans up.
- Stale run cannot publish.
- Large synthetic episode assembles; record memory.

### 8.2 Widget tests to add

- Completed episode shows a single completed state; action sheet does not offer
  a duplicate download.
- Failed episode shows retry, not a fresh download.
- Paused episode shows resume.
- Batch all with some completed reports present vs queued accurately.
- Batch range excludes completed episodes or reports them as present.
- Downloads grouping stays stable while one task progresses.
- Pause/resume controls reflect real state.
- Empty/error states remain accessible.

### 8.3 Device verification

Use the TECNO KL6 unless the human provides another device.

Required flows:

1. Queue three episodes from one series with `maxParallel = 2`. Confirm two
   active and the third starts automatically after one completes.
2. Pause one mid-segment, resume it, and confirm it completes without a second
   task.
3. Pause during the last 5 percent; resume; confirm no stuck running state.
4. Complete an episode, then tap its detail row and use batch download. Confirm
   no duplicate task and a truthful message.
5. Force-stop during a download; relaunch; confirm paused/restored state and
   resume continues only missing segments.
6. Delete a task during assembly; confirm no file and no MediaStore entry.
7. Complete two series with the same title if a fixture is available; confirm
   no silent overwrite.
8. Confirm the notification disappears when only paused tasks remain and
   returns on resume.
9. Confirm the Downloads tab order and grouping survive a restart.
10. Capture `adb` receipts for the task registry, output directory, and service
    state where relevant.

### 8.4 Performance measurements

Record before/after:

- Number of manifest writes for a 300-segment episode.
- Wall-clock time for resume checksum scan.
- Peak RSS during assembly of a representative episode.
- UI rebuild count during ten concurrent progress updates.
- Segment request concurrency (max in flight, per task).
- Time from a slot release to the next task's first request.

Do not claim an optimization without a number.

### 8.5 Evidence and commands

Minimum receipt set at the final commit:

```text
flutter analyze
flutter test --concurrency=1
flutter build apk --release --target-platform android-arm64
```

Plus:

- `docs/DOWNLOAD_RELIABILITY_EVIDENCE.md` with root causes, decisions, test
  names, device screenshots, APK SHA-256, and open loops.
- Raw command output stored under `docs/evidence/`.
- A short note in `README.md` open loops if any gap remains.
- A dated amendment in `spec_flutter_pahebatcher.md` if a public contract
  changed.

Do not include cookie values, clearance values, or signing material in evidence.

---

## 9. Implementation sequence

### Phase 0 — Baseline and decisions

- Run the baseline commands and record output.
- Read all files in section 2.3.
- Record decisions D1–D8.
- Add failing tests for D-01 through D-04 before refactoring.
- Do not change production behaviour yet.

**Exit:** failing tests are deterministic and explain the bugs.

### Phase 1 — Scheduler and runner

- Introduce the scheduler and run token.
- Add `finally` cleanup and refill.
- Fix pause/resume/cancel fencing.
- Keep the old public API while migrating.

**Exit:** D-01, D-03, D-04, D-06 tests pass.

### Phase 2 — Identity, dedupe, and UI truth

- Add `dedupeKey`, `queueSequence`, and enqueue outcomes.
- Update detail and batch UI.
- Fix completed/failed/paused action states.

**Exit:** D-02, D-18 and the UI tests pass.

### Phase 3 — Persistence and integrity

- Serialize registry and manifest writes.
- Add playlist fingerprint and reset-on-drift.
- Add resolution TTL.
- Add restore validation and duplicate consolidation.

**Exit:** D-07, D-08, D-09, D-10, D-13 tests pass.

### Phase 4 — Resources, retries, service

- Implement the global media budget and fair allocation.
- Remove layered retries; make backoff cancellable.
- Fix service lifecycle.

**Exit:** D-05, D-14, D-15 tests pass; measured concurrency matches config.

### Phase 5 — Performance and refactor

- Assembly memory.
- Progress throttling and provider selectors.
- Storage/naming/orphan cleanup.
- Extract remaining components and remove dead state.

**Exit:** performance numbers recorded; analyzer/tests green.

### Phase 6 — Device and handoff

- Run the device matrix.
- Capture evidence and hashes.
- Update docs and open loops.
- Commit locally in small conventional commits.

**Exit:** definition of done below.

---

## 10. Risks and traps

- **Do not add a pump call in only one terminal path.** Success, failure,
  cancel, delete, pause, restore, and dispose all affect capacity. Centralize.
- **Do not use `Future` identity as the only run guard.** A new run can replace
  the map entry; use a generation token and compare both.
- **Do not clear `running` in `pause` without fencing the old run.** The old run
  can still be writing segments or remuxing.
- **Do not await `_persist` while holding scheduler state that blocks
  `schedule`.** Persist outside the admission loop.
- **Do not rely on `createdAt` for order.** Batch enqueue timestamps collide.
- **Do not hash full segment URLs with expiring query tokens.** Normalize the
  fingerprint.
- **Do not let two workers encode the same mutable manifest map.** Snapshot
  synchronously.
- **Do not trust a completed persisted state.** Validate the output.
- **Do not introduce a second retry layer.** Count requests in tests.
- **Do not measure parallel throughput without a gate.** A fast local test can
  complete before overlap is observable.
- **Do not replace the WebView transport or move to isolates as a shortcut.**
  Both are high-risk and need evidence.
- **Do not change MediaStore folder shape or delete semantics without an
  amendment.** Users and evidence depend on them.
- **Do not use wall-clock sleeps to hide races.** Use completers and fake
  clocks.
- **Do not claim a fix from a passing happy-path test.** The defects are
  interleaving bugs; test the interleavings.
- **Watch Android foreground-service limits.** Keep the dataSync rationale and
  the documented 6-hour/24-hour cap.
- **Watch package limits.** `lm_video_download` 1.0.0 parses only the last
  `#EXT-X-KEY` and has no `#EXT-X-MAP`/byte-range/fMP4 support. Detect
  unsupported playlists and fail with a clear error rather than corrupt output.

---

## 11. Definition of done

A handoff is complete only when all of the following are true:

- [ ] D-01 through D-18 are fixed or explicitly deferred with a written reason.
- [ ] All new invariants have tests or assertions.
- [ ] `flutter analyze` reports zero issues.
- [ ] `flutter test --concurrency=1` is fully green.
- [ ] A release arm64 APK builds and installs on the TECNO KL6.
- [ ] The device matrix in section 8.3 passes with screenshots and raw receipts.
- [ ] The task registry, output folder, and notification service show the
      expected state after force-stop/relaunch.
- [ ] Performance measurements are recorded before/after for the items changed.
- [ ] `docs/DOWNLOAD_RELIABILITY_EVIDENCE.md` exists and is accurate.
- [ ] README open loops are updated for any remaining gap.
- [ ] Any public contract change has a dated amendment in the parent spec.
- [ ] No secret, cookie, clearance value, or signing material is committed.
- [ ] Changes are committed locally in small conventional commits. No push.
- [ ] The final report distinguishes verified facts from unverified assumptions.

---

## Appendix A — Test harness changes

`test/data/download_repository_test.dart` currently has a useful fake stack, but
it is insufficient for concurrency tests.

Required changes:

1. `FakeAnimePahe` should resolve a playlist per release or by callback, not one
   shared URL.
2. It should optionally gate resolution with a `Completer`.
3. `FakeAdapter` should record:
   - requested URIs in order,
   - per-path counts,
   - current in-flight count,
   - maximum in-flight count.
4. `buildRepo` should accept:
   - `maxParallel`,
   - `resolveAhead`,
   - a full `DownloadSettings` override,
   - a fake clock and deterministic random,
   - a remux gate,
   - a publish gate.
5. Add a helper that waits for a predicate on `watchTask` with a timeout and a
   useful failure message.
6. Add a registry wrapper that can block the first save, for D-08.
7. Add a manifest writer wrapper that can block between snapshot and rename, for
   D-07.
8. Add a `TaskRunner` test seam so a run can be paused at each phase without
   relying on network timing.

Do not add a new mocking dependency unless the existing hand-written fakes
become unmaintainable. The current project deliberately uses simple fakes.

## Appendix B — Known package and platform limits

- `lm_video_download` 1.0.0 `HlsParser`:
  - keeps only one encryption key (last `#EXT-X-KEY`);
  - does not parse `#EXT-X-MAP`;
  - does not parse byte ranges;
  - assumes TS-style segment concatenation for remux.
- `getBytes` through the WebView is base64-encoded over a JS bridge. Large
  segments increase memory and bridge cost.
- The media transport is a single hidden WebView with serialized navigation and
  a global media cap. More concurrency does not always mean more throughput.
- Android may freeze the app process while an external player is foregrounded;
  the existing `mediaPlayback` service mitigates but does not eliminate this.
- `dataSync` has a 6-hour/24-hour cumulative cap on Android 15+.
- The project has no git remote. Human gates own push, tag, and release.

## Appendix C — Relationship to the parent spec

This document is a delta and a handoff. It does not silently replace the parent
spec.

If a change alters a public contract, add a dated amendment to the relevant
parent section, for example:

- FR-5.3/FR-5.4 for concurrency semantics.
- FR-5.7/FR-5.8 for pause/resume/restore.
- FR-6.x for manifest and playlist fingerprint rules.
- §8.2 for the engine and segment store.
- §8.3 for service lifetime.
- §8.5 for output naming and collision handling.
- §14.2 for new critical tests.

The amendment must name the decision, the date, and the evidence. If reality
contradicts the parent spec and the human has not approved an amendment, stop
and ask.

---

## Closing note

The highest-value work is not a large rewrite. It is making ownership explicit:
one scheduler, one run token, one content key, one persistence writer, one retry
owner, one global media budget. Once those are true, the user-visible bugs stop
being races and become ordinary state transitions with tests.

Fix the lifecycle first. Measure before optimizing. Keep the accepted output,
storage, and playback contracts intact. Leave receipts for every claim.
