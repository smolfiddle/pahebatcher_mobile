# Audit Swarm Findings — 2026-10-21

Stage 4 of The Artifact Method. Two read-only correctness subagents, parallel.
Scope: whole app against `spec_download_reliability_handoff.md` (D-01..D-18,
INV-S1..INV-S15) and `spec_flutter_pahebatcher.md`.

Verdict: the defect register is accurate. Root causes confirmed in code.
Path refinements and new findings below. No file was modified by the swarm.

Severity: critical > high > medium > low.

---

## A. Register confirmations with corrections

All 18 defects D-01..D-18 confirmed. Corrections that change fix design:

1. **D-01 worse:** `pause` (download_repository.dart:206) also frees a slot
   without refill, same as success and `_fail`. Refill must cover every
   transition.
2. **D-03 worse:** pause reaches `_fail` via `NetworkException('Download
   paused')` (:596 caught at :557 as `AppException`). A user pause can mark the
   task failed. Pause must never route through `_fail`.
3. **D-03/D-04:** `_Runtime.cancel` is replaced on resume (:236) while stale
   code still holds and reads the live runtime. A stale cancel path can fail the
   resumed run. Generation token mandatory.
4. **D-05 correction:** `_Runtime.settings` frozen at runtime creation (:198)
   while `_activeCount` reads live `maxParallel` (:332). Budget inputs
   inconsistent mid-run.
5. **INV-S3 gap:** `_activeCount` (:327) drops paused-but-unwinding runtimes
   immediately. A resume can exceed `maxParallel` in-flight.
6. **D-09 correction:** count-mismatch path re-`initialize`s (:436) but leaves
   stale `seg_*.ts` files on disk.
7. **D-11 worse:** pause near completion returns at :468 after `_assemble`
   already wrote and published output. Task shows paused; file exists.
8. **D-13 correction:** restore also demotes `queued` to paused via
   `isResumable` (:292). Queue never auto-continues after restart (tension with
   INV-S2).
9. **D-14 correction:** two service owners (onAllTasksFinished hook :84 and the
   watchTasks subscription :86 in download_providers.dart). `describe` counts
   paused tasks as queued.
10. **D-15 worse:** `autoRetry = false` stops only the inner retry
    (:609). `PaheHttpClient` still retries 5x. Retry-after honored uncapped
    (pahe_http_client.dart:279) on an uncancellable sleep: pause ignored for
    hours inside one segment.
11. **D-17 worse:** peak is 4-5 episode buffers: `readAllSegments` builder +
    `Uint8List.fromList` copy (:638) + Isolate.run send/return copies (:110).
12. **D-18 correction:** `_DownloadAction` (anime_detail_screen.dart:648) has a
    dead paused branch. `paused` is non-terminal, matched at :648 first: paused
    episode shows a disabled "Downloading" spinner and cannot resume from the
    detail screen. Failed falls through to fresh Download (:672) and creates a
    duplicate task.

---

## B. New findings

### Critical / high

| # | Location | Problem | Fix |
| :-- | :--- | :--- | :--- |
| N1 | task_registry.dart:19 | One malformed row throws mid-`map`; `load` returns `[]`. Every task erased on next launch. | Per-row parse, quarantine bad rows, schema version |
| N2 | download_repository.dart:539 + segment_store.dart:110,142,161 | Cancel/delete mid-run: store writes call `taskDirectory.create` after `deleteTask`. Orphan dirs resurrect. | Generation check before store writes; orphan sweep |
| N3 | webview_fetch_transport.dart:155 | `getBytes` bypasses the `_tail` serialization. Media JS interleaves with `_serializedNavigate` from site/image flows. Fetch can run on the wrong origin: `FETCH_ERROR` status 0, then the 5x retry storm. | One queue for all WebView JS work, or a dedicated media WebView |
| N4 | webview_fetch_transport.dart:547 | `_fetch` timeout calls `_reset()`, fails ALL pending media with `DioExceptionType.cancel`. Repository treats it as user cancel: tasks die "Download cancelled", zero retries. | Distinct internal-reset error; scoped teardown |
| N5 | webview_fetch_transport.dart:589 | Any `clearance.invalidate()` flips desired UA → `_ensureWebView` resets the live WebView → same mass-abort as N4. | Never reset for cookie loss; recreate lazily |
| N6 | pahe_http_client.dart:254 | ANY 403 (including an expired CDN segment token) invalidates `cf_clearance` and throws `ChallengeRequiredException`. Wrong recovery path, clearance loss, reset cascade. | Scope 403-challenge to site hosts; CDN 403 means stream expiry → re-resolve |
| N7 | download_notification_service.dart:182 | `ensureRunning`/`stop` unserialized (TOCTOU) across unawaited listener calls. Start-after-stop leaves an idle service forever. `ServiceRequestFailure` swallowed (:197). | Serialize operations; surface failure |
| N8 | download_providers.dart:113 | `downloadTaskIndexProvider` last-wins over a newest-first list: OLDEST task wins duplicate keys. Badge/state shows a stale failed task while a new run downloads. | Prefer newest non-terminal per content key |
| N9 | anime_detail_screen.dart:648 | Dead paused branch (see A.12). | Check paused before `!isTerminal` |
| N10 | webview_fetch_transport.dart:161 | `_withMediaSlot` wakes a waiter without reserving its slot. A new arrival steals it: in-flight count can exceed the cap of 8. | Transfer slot ownership at wake |

### Medium

| # | Location | Problem | Fix |
| :-- | :--- | :--- | :--- |
| N11 | download_repository.dart:558 | Pause/cancel of an in-flight segment is recorded `SegmentState.failed` ("Download paused"). Manifest pollution; bogus failedSegments in UI. | Never write failed records for user stop |
| N12 | download_repository.dart:327 | INV-S3 gap (see A.5). | Count runtimes until the run exits |
| N13 | download_repository.dart:357 | Failed prefetch retried on every `_pump` (both fields null after error). Enqueue bursts re-hit resolve with no backoff. | Retry budget per generation |
| N14 | hls_engine.dart:90 | `_keyCache` shared future captures the first caller's `CancelToken`. One task's pause fails key fetch for all sharers. Cache unbounded across rotated keys. | Task-independent fetch token; evict cache |
| N15 | hls_proxy.dart:62 | `start()` not serialized vs `stop()`/second `start()`. `_keepAliveActive` set after `await onStarted`: native mediaPlayback service can leak. | Mutex; set flag before await; fence stale start |
| N16 | hls_proxy.dart:157 | `_playlists` caches bodies forever. Rotated CDN tokens 403 on replay after mpv seek/restart. Route maps grow unbounded. | TTL playlist cache; evict stale routes |
| N17 | hls_proxy.dart:173 | Every range request fetches the whole upstream segment into memory, no cache. Seek = N full re-fetches. | Cache segment bytes or forward Range upstream |
| N18 | animepahe_repository.dart:313 | `resolveStream` falls back to any-audio candidates when the requested audio is missing. DUB bytes can be enqueued under a SUB label. Batch path force-sets config audio with no `availableAudio` probe (anime_detail_screen.dart:57). | Fail or label honestly; probe in batch too |
| N19 | download_destination.dart:273 | `publish` swallows `PlatformException`. Silent downgrade to the app-private file while UI reports a published `Download/PaheBatcher` episode. | Surface failure or record output location |
| N20 | anime_detail_screen.dart:523 | `_stream` modal spinner stuck if context unmounts before pop, or on a non-`Exception` Error (barrierDismissible false, canPop false). | Pop in finally via dialog context |
| N21 | download_repository.dart:222 | `resume` allowed on a live run: flips state to `queued` under an active run which then overwrites. | Refuse when `runtime.running` |
| N22 | config_repository.dart:180 | Concurrent `save` shares a fixed `config.json.tmp` name: torn write/rename race. | Unique temp name; serialized save |

### Low

| # | Location | Problem |
| :-- | :--- | :--- |
| N23 | download_repository.dart:410,445,465 | `_tasks[taskId]!` throws when cancel/delete lands mid-run; generic catch maps it to `StorageException('Download failed')` |
| N24 | download_repository.dart:156 | `watchTask` keeps consuming the controller after task removal; listener leak until dispose |
| N25 | download_repository.dart:198 | `_Runtime.settings` frozen at creation (also A.4) |
| N26 | download_repository.dart:575 | `Future.wait(workers)` lets siblings keep fetching after a `ChallengeRequiredException` rethrow |
| N27 | download_repository.dart:620,143 | `_updateProgress` emits full sorted list per segment; `tasks` re-sorts per emission (D-16 detail) |
| N28 | segment_store.dart:45 | `SegmentManifest.updatedAt` frozen at `initialize` |
| N29 | download_notification_service.dart:236 | `describe` counts paused as "queued" |
| N30 | download_notification_service.dart:217 | `_push` throttle drops updates instead of deferring; notification can freeze stale |
| N31 | download_destination.dart:280 | `deletePublished` swallows failure; MediaStore orphan after delete |
| N32 | animepahe_repository.dart:66 | `_variantSessions`/`_audioAvailability` unbounded, never expire |
| N33 | download_providers.dart:51 | `ref.read(configControllerProvider)` snapshot: outputDir/quality changes never rebuild the repository |
| N34 | anime_detail_screen.dart:347 | Tile prefers a completed task across audios; play can open the other audio's file |
| N35 | hls_engine.dart:37 | `_keyCache` unbounded (pairs with N14) |
| N36 | download_repository.dart:759 | `_persist` callers unordered (D-08 detail; writer queue needed) |

---

## C. Split-design adjustments (handoff spec §5)

1. `SegmentStore` is constructed directly in `_store()` (download_repository.dart:761). No seam to block between snapshot and rename (handoff A.7). Inject a `SegmentStore Function(taskId)` factory or writer interface.
2. `writeManifest` must snapshot the segment map synchronously at the call site, before any await (segment_store.dart:142 encodes after `create`).
3. `TaskRegistry` needs a writer queue, schema version, a blockable `save` (handoff A.6), and per-row load validation. Keep `save(List)` shape.
4. `HlsEngine.resolvePlan` must expose fingerprint inputs for `playlistHash`: mediaSequence exists; normalized segment paths, key path, and selected variant are missing.
5. `DownloadTask.fromJson` strict-casts `createdAt`/`updatedAt`; `SegmentRecord.fromJson` strict-casts `index`. New fields (`dedupeKey`, `queueSequence`, `playlistHash`, `runGeneration`) must default; parse must never throw the whole list (N1).
6. `enqueue` must return an outcome union (queued/present/reactivated/skipped). Callers to migrate: `_queueSelected`, `_queueMany`, `_enqueueEpisode`.
7. `_Runtime` is private and mutable with no generation. Target `RunToken{taskId, generation, cancel}` with `beginRun()`. Replace the `identical(_running...)` guard (:344) with (taskId, generation) match.
8. `_pump` is called inline from transitions. Target coalesced `schedule()` via microtask, callable from enqueue/resume/pause/cancel/delete/restore/`finally`.
9. Service lifecycle is split between hook and subscription (N7, A.9). One scheduler-level runnable-work signal decides (decision D6). `_maybeStopService` checking `_runtime.isEmpty` is incompatible with kept-paused runtimes and would never fire.
10. Test harness: `buildRepo` hard-codes `maxParallel: 1`; `FakeAnimePahe` returns one shared URL. Parameterize per handoff WS-H and Appendix A.

---

## D. Test coverage gaps

1. No interleaving tests at all for D-01 refill, D-03 pause/resume mid-run, D-04 stale run, D-07 manifest write race, D-08 save ordering, D-09 playlist drift, D-11 cancel-during-assembly, D-13 restore file check. Gate-based tests required (register §3).
2. No request counting across retry layers (25-attempt worst case). No assert that `autoRetry = false` still retries at the HTTP layer. No pause-during-backoff exit test.
3. Zero tests for `WebViewFetchTransport`: media slot cap/overshoot (N10), fairness, origin race (N3), `_reset` cascade (N4), cancel propagation.
4. `pahe_http_client_test.dart` missing: CDN 403 clearance-invalidation side effect (N6), retry-after cap, cancel-token propagation, media single-attempt policy.
5. `hls_proxy_test.dart` missing: concurrent start/stop race (N15), token-rotation playlist refresh (N16), range behaviour (N17), `_cancel!` after stop, keep-alive leak.
6. `download_notification_service_test.dart` missing: ensureRunning/stop race (N7), ServiceRequestFailure path, paused-only service semantics (D-14).
7. Downloads UI missing: task-action matrix, `_DownloadAction` state tests (would catch N9), batch snackbar truth (D-18), duplicate-key index precedence (N8).
8. `animepahe_repository_test.dart` missing: `resolveStream` audio-fallback mismatch (N18), ttl, extraction failures; `availableAudio` cache.
9. No D-12 naming-collision test (same-title series, two qualities).
10. No keep-alive pairing test under interleaving.

---

## E. Fix-round priorities

Order follows the register workstreams, with new findings inserted:

1. **WS-A/C (lifecycle):** D-01, D-03, D-04, D-06, N21, N23 + `RunToken`/generation (C.7, C.8).
2. **WS-B (identity/UI truth):** D-02, D-18, N8, N9.
3. **WS-D (persistence):** D-07, D-08, D-13, **N1**, N2, N11, N28.
4. **WS-E (expiry/transport):** D-09, D-10, **N3, N4, N5, N6**, N13, N14, N16.
5. **WS-F/G (budget/retries/service):** D-05, D-14, D-15, N7, N10, N12, N29, N30.
6. **WS-H (harness + all D-listed interleaving tests).**
7. **P1:** D-12, D-16, D-17, N15, N17, N18, N19, N20, N22, N33.

New criticals N1 and N3-N6 are not in the register and change fix design:
N1 is data loss; N3-N6 are the transport reset/403 cascade family and should be
fixed together with WS-E.
