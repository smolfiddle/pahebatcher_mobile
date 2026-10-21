# Download Reliability Evidence

Date: 2026-10-21
Spec: `spec_download_reliability_handoff.md` (PBM-HANDOFF-001, v1.0)
Parent: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended)
Branch: `fix/download-reliability`
Audit input: `docs/AUDIT_SWARM_2026-10-21.md`

## Baseline (before the fix round)

```text
flutter analyze
No issues found! (ran in 10.2s)

flutter test --concurrency=1
+122: All tests passed!
```

## Decision gates (handoff section 7)

Recorded 2026-10-21, developer-approved defaults. Deviations noted inline.

| Gate | Decision | Note |
| :--- | :--- | :--- |
| D1 | One task per `(animeSessionId, episodeNumber, audio)`. `enqueue` returns the existing completed task and reports `already downloaded at <quality>`. To change quality the user deletes the download first. | Recommended default. Prevents duplicate files and silent replacement. |
| D2 | Reuse the task. Failed reactivates to `queued` with cleared error and a new generation. Paused returns unchanged from batch (`already present`); a direct single-episode retry resumes it. | Recommended default. |
| D3 | Persisted monotonic `queueSequence` assigned at creation. A re-enqueued deleted task goes to the back. Restore preserves sequence. `maxParallel = 1` is strict FIFO. | Recommended default. |
| D4 | One global media budget equal to the WebView transport cap (8 by default), allocated fairly across active tasks with a per-task ceiling of `hlsWorkers`. For `maxParallel = 2`, `hlsWorkers = 8`: four each while both are active; unused capacity goes to the other task. | Recommended default. |
| D5 | The segment downloader owns retries. Media byte requests use a single-attempt HTTP policy. `autoRetry = false` disables all automatic retries. Challenge and parse errors are not retried automatically. | Recommended default. |
| D6 | Stop the foreground service when no runnable work exists. Paused tasks remain resumable and restart the service on resume. | Recommended default. |
| D7 | Keep clean series/episode names for the common case. An existing file owned by a different task gets a stable short session suffix in the name. The resolved output path is persisted. Never overwrite another task's output silently. | Recommended default. |
| D8 | Reset the task's segment store when the playlist fingerprint changes. Reliability beats preserving partial progress from a different playlist. | Recommended default. |

## Invariant coverage plan

Every INV-S1..INV-S15 gets a test or an assertion in the fix round. Mapping
lives in the test files; gaps are listed in the open loops until closed.

## Work log

(Filled per workstream commit.)
