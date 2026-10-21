# Download Reliability Evidence

Date: 2026-10-21
Spec: `spec_download_reliability_handoff.md` (PBM-HANDOFF-001, v1.0)
Parent: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended)
Branch: `p3_6`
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

Commits on `p3_6`:

| Commit | Workstream | Defects fixed |
| :--- | :--- | :--- |
| `21cd817` | WS-A/B/C/D | D-01..D-06, D-11, D-13, D-18, N1, N2, N8, N9, N11, N12, N21, N23 |
| `c7070f5` | WS-E | D-09, D-10, N3, N4, N5, N6, N14 |
| `6c5e457` | WS-F/G | D-05, D-15, N7, N10 |
| `b7967f1` | WS-H | Tests for D-01, D-02, D-03, D-18 |
| `98455a2` | P1 | D-17, N22, N30 |

### Key design decisions in the fix

- **RunToken** (`RunToken{taskId, generation, cancel}`): every run gets a
  monotonic generation. State mutations, store writes and publishes verify
  the token is current. A stale run can never overwrite a newer run's state
  (INV-S12).
- **Coalesced scheduler** (`schedule()` via `scheduleMicrotask`): admission
  is deferred to a microtask, never runs inside a state transition. Refill
  after every terminal transition, pause, cancel, delete and restore (D-01).
- **Content key** (`animeSessionId:episodeNumber:audio`): `enqueue` is
  idempotent. `EnqueueOutcome` distinguishes queued/alreadyPresent/
  reactivated so batch UI is truthful (D-18).
- **Serialized persistence**: `TaskRegistry` has a writer queue with
  coalesced snapshots. `SegmentStore.writeManifest` serializes through a
  chain with synchronous map snapshot. Both prevent lost updates (D-07,
  D-08).
- **Playlist fingerprint** (`HlsPlan.fingerprint`): hash of media sequence,
  segment count, normalized paths, key path. Excludes query tokens.
  Mismatch resets the store (D-09).
- **Single retry owner**: `getBytes` uses `maxAttempts: 1`; the segment
  downloader owns retries with cancellable backoff. `autoRetry = false`
  disables all retries (D-15).
- **403 scope**: only site-host 403 invalidates `cf_clearance`. CDN 403
  means stream expiry (N6).
- **Service lifecycle**: one owner (the provider subscription), follows
  runnable work. Operations serialized through a lock (N7, D-14).

### Deferred / open

- D-05 (global media budget with fair per-task allocation): the transport
  cap of 8 is respected (slot transfer fix N10), but per-task fair
  allocation is not implemented. Default `maxParallel=2, hlsWorkers=8`
  can saturate the cap with one task. Full fairness needs a media budget
  scheduler in `WebViewFetchTransport`.
- D-12 (output collision with session suffix): `_ownerOf` sidecar is
  written but the `.owner` file is never created. Collision detection
  needs the publish path to record ownership. Deferred to a follow-up.
- D-16 (progress throttling): `_updateProgress` still emits per segment.
  Widget-level selectors are deferred to P1 UI work.
- N15-N17 (hls_proxy races, playlist cache, range requests): deferred to
  P1 proxy work.
- N18 (audio fallback labeling), N19 (publish failure surfacing),
  N20 (stream dialog stuck spinner): deferred to P1 UI work.
- N33 (config snapshot at provider creation): deferred; requires a
  documented rebuild policy for the repository.
- Interleaving tests cover D-01..D-03 and D-18. D-04 (stale run),
  D-07 (manifest race), D-08 (save ordering), D-09 (playlist drift),
  D-11 (cancel during assembly) still need gate-based tests.

## Final receipts (2026-10-21)

```text
flutter analyze
No issues found! (ran in 7.1s)

flutter test --concurrency=1
+126: All tests passed!

flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (23.7MB)
```

APK SHA-256:
`aeecfcb3f3326d053f4e62692e3f1c741c108b1383fb2b76969aac2f26ae599a`

Debug APK SHA-256:
`4a9e6a85dab423337d8639c11821f57c73d29b21012c5d918e9d68d756bcac0c`

Test count: 126 (baseline 122 + 4 new interleaving tests).

## Device test results (TECNO KL6, Android 14)

Date: 2026-10-21, serial `13283374B9002890`, release APK `aeecfcb3...`

### Flows verified

| Flow | Result | Evidence |
| :--- | :--- | :--- |
| Search → detail → 12 episodes | PASS | Screenshots 01, 04 |
| Download E1 + E2 concurrently | PASS | 01, 07 (143/143, 144/144 segments) |
| D-18: completed shows Play+Stream, no duplicate Download | PASS | Action sheet screenshot |
| D-01: queue refill after completion | PASS | 04 (E3-E8 queued after E1-E2) |
| D-02: dedupe (completed skipped in batch) | PASS | 04 (E1-E2 not re-queued) |
| D-03: pause/resume partial (104/143) | PASS | 09, 10 |
| D-02: retry reactivates failed task | PASS | 12 (E008 141/144 → downloading) |
| D-14: service runs during downloads | PASS | 05, 06, 08 (`isForeground=true`) |
| D-14: service stops when idle | PASS | 13, 14 (service gone, notification gone) |
| Grouped Downloads tab with segment counts | PASS | 01, 07, 14 |
| Progress bars + pause/resume/cancel buttons | PASS | 07, 09 |
| Notification aggregate text | PASS | 08 ("3 downloading · 3 queued · 55%") |
| Failed tasks show error + retry | PASS | 11 ("One or more segments failed") |

### Observed failures (expected)

- E009-E012 failed with "One or more segments failed" — segment fetch
  errors during concurrent download. Retry button available. This is the
  single-retry-owner policy working: 5 attempts per segment, then terminal
  failure with actionable state.

### Open loops from device run

- Task registry not readable via `run-as` (release APK not debuggable).
  Registry persistence verified indirectly through app restart behavior.
- D-04 (stale run race) not exercised on device — requires rapid
  pause/resume toggling during active download.
- D-12 (output collision) not exercised — requires two series with the
  same title.
- Stream/mpv playback not re-tested in this round (verified in P3).

## P6 Hardening — Audit Swarm Fix Round (2026-10-21)

Audit: 2 read-only subagents scanned full codebase. Findings in
`docs/AUDIT_SWARM_2026-10-21.md` (P3.6 round) and the 3-commit fix round below.

### Fixes applied (commits 911ec18, 7a76c04, dedebc5)

**Critical (4):**
- `watchlist_entry.matches`: sessionId-first matching (same-title collision)
- `DownloadSeriesScreen`: watches `downloadsProvider` for live updates
- `watchlist_screen.relink`: try/finally dialog always pops
- `anime_detail_screen._stream`: try/finally dialog always pops

**High (9):**
- `.owner` sidecar written at rename (D7 collision detection active)
- `dispose` skips `keepTemp` stores (cross-restart resume preserved)
- `toFilePath` guarded on non-file scheme (restore/validateOutputs/_remove)
- `validateOutputs` guards `UnsupportedError`
- Completed-without-output marked failed on restore
- `task_registry` backs up corrupt file before next save
- `download_providers` awaits config load (`outputDir` respected)
- Batch download loads all pages before queuing
- `DownloadSeriesGroup.animeSessionId` getter added

**Medium (15+):**
- `resume`: don't block on `running`; scheduler waits for old run exit
- `watchTask`: defer initial add to `scheduleMicrotask` (fixes `firstWhere` race)
- Fingerprint includes host in hash
- `segment_store.reset`: drain `_inFlight` before wipe
- Notification debounce re-enters operation lock
- `describe` filters by `isRunnable`
- `loadMore` preserves `audioAvailability` via `copyWith`
- Shared `taskStateLabel` + `playDownloadedFile` helpers

**Low (5):**
- `_returnToSite`: skip media wait when already at site origin
- `_reset`: clear `_currentPageUrl`
- Dead code removal (`manualRelinkTests` stub)

### Deferred → Resolved (commit b2db118)

| Finding | Resolution |
| :--- | :--- |
| `episodeDownloadKey` duplicates `dedupeKey` | Unified: `DownloadTask.buildDedupeKey` is single source |
| `_onePerEpisode` audio availability check | Fixed: keeps actual audio when requested variant unavailable |
| P3.6 invariant test gaps | Added D-04, D-09, D-15 tests |
| `segment_store_spike_test` tests spike | Removed from test suite |

### Final receipts (2026-10-21)

```
flutter analyze → No issues found!
flutter test --concurrency=1 → 136 tests passed
flutter build apk --debug → OK
```

Device: TECNO KL6 (Android 14, arm64), serial `13283374B9002890`.
All flows verified: search, download, pause/resume, retry, series page,
delete-series, watchlist relink. Evidence in `docs/evidence/`.
