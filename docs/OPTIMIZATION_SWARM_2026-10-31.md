# Optimization Swarm Findings — 2026-10-31

TAM audit swarm (Stage 4 pattern) for the P6.5 optimization round. Two
read-only subagents, parallel, whole codebase:

- **Performance agent** — startup, UI emission path, memory, network
  throughput, storage I/O, battery/service, isolate usage.
- **Structure agent** — refactor seams, duplication, dead code,
  parser/live-API parity, error handling, provider smells, test gaps.

Verdict: the P3.6/P6 reliability core (RunToken fencing, coalesced
scheduler, serialized persistence, store fencing) is solid and holds.
The debt has moved to the seams around it. The swarm's headline: the P6
N33 fix inverted into a **user-triggerable data-loss bug** (any settings
change disposes the download engine and deletes in-flight segments), a
correctness bug survived inside the "single retry owner" fix, and dub
discovery is dead because the parser drifted from the live API. No
performance instrumentation exists — every number in the registers is
derived from code reading, not profiling; the first fix round must
establish baselines.

Severity: critical > high > medium > low. No file was modified by the
swarm. This document is the P6.5 input register.

---

## A. Confluence (independent double-findings)

Two findings were reported by both agents separately and are the same
defect. They keep their IDs for traceability.

| Defect | Performance ID | Structure ID | Note |
| :--- | :--- | :--- | :--- |
| Config change rebuilds the repository; `dispose()` deletes non-completed segment stores | PERF-01 (critical) | ARCH-01 (critical) | Both rank it #1. Introduced by the P6 N33 fix overshoot (`ref.read` → `ref.watch` on the whole config provider). |
| `missingOrCorrupt` full read+SHA-256 of every segment, twice per run, on the main isolate | PERF-03 (high) | ARCH-12 (medium) | Post-flight pass duplicates the write-time hash; pre-flight needed for resume (FR-6.3) should move off the UI isolate. |

---

## B. Performance register (PERF-01..PERF-12)

| ID | Location | Problem (one line) | Severity | Effort |
| :-- | :--- | :--- | :--- | :--- |
| PERF-01 | download_providers.dart:51,106-110 | Any config change disposes the live engine: runs cancelled, non-completed segment stores deleted, service stopped, repository rebuilt + re-restored — per slider tick | critical | S |
| PERF-02 | webview_fetch_transport.dart:513-515 | Site fetches busy-wait for `_mediaInFlight == 0`, which never happens under a saturated download: search/detail/next-resolve freeze during batch downloads; 50ms poll loop | high | M |
| PERF-03 | download_repository.dart:854,904 | `missingOrCorrupt` reads + SHA-256s every segment file on the main isolate — once at run start (resume) and again over the entire episode after download | high | S |
| PERF-04 | hls_engine.dart:109-119, segment_store.dart:216 | AES-128 decrypt (pure-Dart pointycastle), `sha256.convert`, and `base64Decode` per segment run on the UI isolate; 8 workers serialize into ~100-400ms main-isolate blocks per wave | high | M |
| PERF-05 | webview_fetch_transport.dart:399-406 | JS bridge builds segment bytes as an O(n) `binary +=` string then `btoa`, then ≥3 more copies across bridge/Dart — ~6-8x transient memory per in-flight segment x 8 slots | high | M |
| PERF-06 | segment_store.dart:176-191 | Full manifest JSON encode + temp write + fsync + rename per segment completion: O(n²) encode per episode, 2 fsyncs per segment (~286 fsyncs for 143 segments) | medium | M |
| PERF-07 | download_repository.dart:872,967-977 | Per-segment emission: full task-list sort + broadcast per segment; subscriber makes an `isRunningService` method-channel round trip per emission before the cheap text compare | medium | S |
| PERF-08 | download_providers.dart:124-144, anime_detail_screen.dart:351 | `downloadTaskIndexProvider` rebuilds the whole index per emission; every visible `_ReleaseTile` and both downloads screens regroup/resort the full list per segment | medium | M |
| PERF-09 | anime_detail_screen.dart:836-837 | Batch enqueue awaits `repository.enqueue` per release: per-item full-registry JSON encode + fsync + UI emission — O(n²) persistence for a 100-episode batch | medium | S |
| PERF-10 | home_shell.dart:18-23, downloads_screen.dart:19-35 | Startup stats every completed output twice (restore + `validateOutputs`), sequentially on the main isolate, because IndexedStack eagerly constructs the Downloads tab | low | S |
| PERF-11 | poster_providers.dart:32-43 | PosterLoader caches up to 96 full-res posters; each poster is a full WebView navigation cycle serialized on `_tail`; no decode downscale | low | S |
| PERF-12 | download_repository.dart:225-244 | `watchTask` leaks one uncancellable broadcast subscription per call for the repository lifetime; currently test-only | low | S |

### PERF-01 — Config change rebuilds (and disposes) the download engine; slider drag aborts downloads and deletes partial segments

- **Symptom:** Changing any setting while episodes download aborts every
  active run, deletes all partial segment files (resume restarts from
  zero), stops and restarts the foreground service, and flashes the
  Downloads tab back to a loading spinner. Dragging the "Segment
  workers" slider fires the whole cycle once per tick.
- **Evidence:** `download_providers.dart:51` — `final configAsync =
  ref.watch(configControllerProvider);` inside the FutureProvider;
  `:106-110` dispose calls `repository.dispose()`;
  `download_repository.dart:559-564` dispose deletes stores of
  non-completed tasks. `AppConfig` has no `operator ==`
  (app_config.dart:26-206), so every `update()` notifies.
  `settings_screen.dart:325` uses a continuous `Slider` with no
  `onChangeEnd`, and config_repository.dart writes config.json per tick.
- **Root cause:** The P6 fix for N33 ("config never rebuilds the
  repository") replaced `ref.read` with a whole-provider `ref.watch`,
  overshooting from "never rebuilds" to "rebuilds on every settings
  change". The destructive `dispose()` was safe only when dispose ran at
  process teardown.
- **Required fix:** Read config once at provider creation (or select
  only structural fields such as `outputDir` via a dedicated provider
  with a documented rebuild policy). Make `dispose()` non-destructive:
  cancel runs and close streams, but leave segment directories on disk
  (restore reconciles them; N2 fencing makes stale writes safe). Debounce
  sliders with `onChangeEnd`.
- **Verification:** Widget test — update config mid-gated-download,
  assert repository instance retained and segment files intact. Device:
  start a download to 50%, change quality, verify progress continues.
  Measure: 0 repository rebuilds across a full slider sweep.
- **Risk/effort:** S. Re-check the `publish` null-vs-set decision against
  the one-shot read.

### PERF-02 — Site requests starve behind saturated media slots; `_returnToSite` is a 50ms busy-poll

- **Symptom:** While any download runs at full media concurrency, search,
  detail pages, and the next episode's resolution stall until the queue
  drains or pauses; each stalled site request spins a 50ms timer loop.
- **Evidence:** `webview_fetch_transport.dart:513-515` — `while
  (_mediaInFlight > 0) { await Future<void>.delayed(50ms); }` inside
  `_returnToSite`, called before every site fetch (`:535`).
  `:160-180` slot transfer keeps the counter pinned at the cap (default
  demand 2×8=16 > cap 8), so the drain condition is never met until the
  queue empties.
- **Required fix:** Signal-based drain (Completer on the final slot
  release) plus one reserved site-priority media slot; bounds the origin
  ping-pong to at most one navigation per site request.
- **Verification:** Transport test with a fake JS bridge: saturate 8
  slots with gated fetches, assert a `getText` completes without
  releasing download slots (target < 1s vs unbounded). Device: search
  time-to-results during a 2-episode batch.
- **Risk/effort:** M — most fragile class (N3/N4/N5/N10 history); keep
  the change minimal.

### PERF-03 — Full-file SHA-256 scan of every segment on the main isolate, twice per run

- **Symptom:** Resuming a task at 70% janks the UI for the read+hash of
  ~70% of the episode; every completed episode re-reads and re-hashes
  100% of its bytes immediately before assembly (~400MB flash reads and
  two full hashes on the UI thread for a ~200MB episode).
- **Evidence:** `download_repository.dart:854` (pre-flight, needed for
  resume) and `:904` (post-flight over all segments, including ones just
  hashed at write). `segment_store.dart:234` — sequential
  `sha256.convert(await file.readAsBytes())` on the calling isolate;
  write time already computed the checksum (`:216`).
- **Required fix:** Replace the post-flight `:904` call with an
  existence+size check (`record.bytes` vs `file.length()`); move the
  pre-flight scan into `Isolate.run` or hash lazily in the worker loop.
- **Verification:** Truncation still caught at resume (size mismatch);
  measure resume-checksum wall clock and main-isolate blocked time
  before/after (handoff §8.4 list).
- **Risk/effort:** S.

### PERF-04 — Per-segment crypto/hash/base64 on the UI isolate

- **Symptom:** Frame drops and capped throughput while 8 workers complete
  segments: pure-Dart AES-128-CBC, SHA-256, and base64 decode run on the
  main isolate; the worker pool's parallelism is fake for CPU work.
- **Evidence:** `hls_engine.dart:109-119` synchronous `HlsDecryptor.decrypt`
  (pointycastle, `Uint8List.fromList` extra copy);
  `segment_store.dart:216` hash; `webview_fetch_transport.dart:239`
  `base64Decode`. Spec 8.3 amendment keeps the engine on the main
  isolate, so all of it lands on the UI thread.
- **Required fix:** Wrap the decrypt+hash stage per segment in
  `Isolate.run` (input: encrypted bytes + key/iv; output: plaintext +
  digest). Persistent worker isolate only if measurements justify (P2).
- **Verification:** Profile timeline: main-isolate frame time and segment
  completion rate for a 143-segment episode before/after; 99th-percentile
  frame < 16ms during steady download.
- **Risk/effort:** M — measure isolate copy cost vs CPU win.

### PERF-05 — Base64 JS bridge: O(n) string concatenation and multiplied copies

- **Symptom:** ~6-8x transient memory per in-flight segment across the JS
  and Dart heaps; at 8 concurrent multi-MB segments, ~100-150MB avoidable
  churn on a 4GB device plus GC pressure.
- **Evidence:** `webview_fetch_transport.dart:399-406` — JS `var binary
  = ''; for (i += 8192) binary += String.fromCharCode.apply(...)` then
  `btoa(binary)`; same in `_imageScript` (`:425-427`); Dart side
  `base64Decode` after a platform-channel string (`:239`, `:716`).
- **Required fix:** In `_bytesScript`, use `response.blob()` +
  `FileReader.readAsDataURL` (native encoder, no JS string building),
  strip the data-URL prefix; optionally chunk bridge posts (~1MB).
- **Verification:** Byte-for-byte fixture test; `dumpsys meminfo` peak
  during an 8-slot wave before/after (target ≥30% transient reduction).
- **Risk/effort:** M — localized to the two script builders.

### PERF-06 — Manifest fully rewritten per segment completion

- **Symptom:** ~143 manifest encodes of a growing record list + ~286
  fsyncs per 143-segment episode; a 300-segment episode encodes ~45,000
  records cumulatively on the main isolate.
- **Evidence:** `download_repository.dart:869-870` — per worker, per
  segment: `manifest.segments[index] = record; await
  store.writeManifest(manifest);`; `segment_store.dart:176-191` —
  synchronous `jsonEncode(manifest.toJson())` + `flush: true` + rename
  per call.
- **Required fix:** Coalesce `writeManifest` on a ~250ms trailing timer
  (the chain already serializes; a lost tail record merely re-downloads
  one segment), or the handoff §5.5 append-only journal with atomic
  compaction.
- **Verification:** Write counter for a 300-segment fake episode (before
  ~300, target ≤ ~40); force-stop mid-download, resume, assert no
  re-download beyond the coalesced window.
- **Risk/effort:** S (coalescing) / M-L (journal). Start with coalescing.

### PERF-07 — Emission pipeline runs full-list work and a platform-channel call per segment

- **Symptom:** During an 8-worker download the broadcast fires at
  segment-completion rate; each emission sorts the entire task list and
  the service subscriber makes an `isRunningService` method-channel round
  trip before the cheap text compare.
- **Evidence:** `download_repository.dart:872` per-segment
  `_updateProgress` → `:1143-1146` `_controller.add(tasks)` where `tasks`
  re-sorts (`:195-205`); `download_providers.dart:90-105` — subscriber
  calls `ensureRunning` per emission; `download_notification_service.dart:77-79`
  awaits `isRunningService` (method channel) before `:112`'s text
  compare.
- **Required fix:** (a) Hoist a text-equality/cached-flag fast path in
  front of the lock; (b) implement D-16 throttling (~4 Hz per task;
  immediate on state transitions).
- **Verification:** 100 progress mutations in 1s → ≤5 emissions and ≤5
  `isRunningService` calls; profile-mode rebuild count of a probe widget.
- **Risk/effort:** S.

### PERF-08 — Every emission rebuilds the task index and every visible tile

- **Symptom:** All visible `_ReleaseTile`s rebuild at segment-completion
  rate; the Downloads tab regroups and re-sorts the full list per
  emission even when one task's percentage changed.
- **Evidence:** `download_providers.dart:124-144` — index provider
  rebuilds per emission; `anime_detail_screen.dart:351` — every tile
  watches it; `downloads_screen.dart:74,95` and
  `download_series_screen.dart:22-27` regroup per emission.
- **Required fix:** Per-content-key family provider over one internal
  index (Riverpod `select`), memoized grouping keyed on list identity.
- **Verification:** Widget test: one task's progress rebuilds exactly its
  own tile; profile rebuild counts on a 12-row detail screen.
- **Risk/effort:** M — provider graph surgery; key semantics already
  settled (`buildDedupeKey`).

### PERF-09 — Batch enqueue persists and emits once per episode (O(n²) registry writes)

- **Symptom:** Queuing a season: each awaited `enqueue` performs a full
  `tasks.json` encode+fsync and a full-list emission — up to 100 of each
  for a 100-episode batch while the snackbar is pending.
- **Evidence:** `anime_detail_screen.dart:836-837` and `:67-68` —
  sequential awaited enqueues; `download_repository.dart:321` —
  `_persist(); _emit(); schedule();` per enqueue;
  `task_registry.dart:105-115` — full re-encode per save.
- **Required fix:** `enqueueMany` that mutates all tasks, persists once,
  emits once, schedules once; migrate the two batch callers.
- **Verification:** Counting registry wrapper: 50 releases → exactly 1
  write and 1 emission (before: 50 each). Device: snackbar latency for a
  100-episode batch.
- **Risk/effort:** S.

### PERF-10 — Startup validates completed outputs twice, sequentially, eagerly

- **Symptom:** Every launch performs two sequential stat passes over
  every completed output: `restore()` and `validateOutputs()` triggered
  by the Downloads tab being eagerly constructed inside the IndexedStack.
- **Evidence:** `download_repository.dart:462-489` (restore check) vs
  `:504-530` (validateOutputs); `home_shell.dart:18-23` (IndexedStack);
  `downloads_screen.dart:19-35` (initState `_validate()`).
- **Required fix:** Let `restore()` record the validated set; skip the
  tab's auto-validation until the next pull-to-refresh or a documented
  window.
- **Verification:** Count `File.exists` calls at launch for a
  20-completed-task library (before ~40, target ~20).
- **Risk/effort:** S.

### PERF-11 — Posters: full-res byte cache and per-poster WebView navigation cycles

- **Symptom:** One full WebView navigation cycle (navigate away → fetch →
  return) per poster, serialized on `_tail`/`_navigationTail`; up to 96
  full-resolution posters retained and decoded at native resolution.
- **Evidence:** `poster_providers.dart:16,34` — unbounded-size byte
  cache; `webview_fetch_transport.dart:324-374` — `_loadImage` navigates;
  `anime_poster.dart:73-79` — `Image.memory` without `cacheWidth`.
- **Required fix:** Decode with `cacheWidth` sized to the largest tile;
  cache the downscaled raster; longer term, decouple posters from the
  media transport.
- **Verification:** `dumpsys meminfo` on a 20-result search
  before/after; navigation count unchanged.
- **Risk/effort:** S.

### PERF-12 — `watchTask` leaks one broadcast subscription per call

- **Symptom:** Each call adds an anonymous listener on the global
  emission stream for the repository's lifetime; latent (test-only
  callers today), but turns every per-segment emission into N fan-outs.
- **Evidence:** `download_repository.dart:227-233` — inner
  `_controller.stream.listen` never stored/cancelled (N24 refinement).
- **Required fix:** Store the subscription, cancel in `onCancel`, close
  the per-task controller on terminal state/removal.
- **Verification:** Listener-count test seam; 50 watchTask calls + 1000
  emissions.
- **Risk/effort:** S.

---

## C. Structure register (ARCH-01..ARCH-15)

| ID | Location | Problem (one line) | Severity | Effort |
| :-- | :--- | :--- | :--- | :--- |
| ARCH-01 | download_providers.dart:51 + download_repository.dart:560-564 | `ref.watch(configControllerProvider)` rebuilds the repository on ANY config change; `dispose()` then deletes every non-completed task's segment store — silent progress wipe (= PERF-01) | critical | S |
| ARCH-02 | animepahe_parser.dart:60, animepahe_repository.dart:193-214 | Parser expects a top-level `anime` object the live `m=release` no longer returns: fallback title `'Anime <session>'` permanently disables dub-session discovery; test fixtures pin the stale shape | high | M |
| ARCH-03 | pahe_http_client.dart:266 | `attempt == retry.attempts` compares against the default policy, not the effective `attempts`: single-attempt media requests on retryable errors sleep uncapped retry-after once and throw `NetworkException('Request failed', cause: null)`, swallowing the real error | high | S |
| ARCH-04 | download_repository.dart (1206 lines) | Handoff §5.1 split never executed; facade/scheduler/runner/store/assembler still one mutable class | high | L |
| ARCH-05 | animepahe_parser.dart:100-113, download_task.dart:179 | `episode` only, `number.round()`; `episode2`/`edition`/`disc` ignored — editions and 7.5-style episodes collide on the dedupe key ("already downloaded" for a different edition) | medium | M |
| ARCH-06 | animepahe_repository.dart:216, watchlist_providers.dart:146, download_series_group.dart:57, watchlist_entry.dart:9 | Four title normalizers with divergent semantics — grouping, relink, watchlist match and discovery can disagree on the same title | medium | S |
| ARCH-07 | watchlist_repository.dart:54, config_repository.dart:78, task_registry.dart:107, segment_store.dart:186 | Atomic temp+rename re-implemented 4x with 3 token schemes; watchlist still uses a fixed `watchlist.json.tmp` — the exact race N22 fixed for config | medium | S |
| ARCH-08 | webview_fetch_transport.dart:221-238, 324-374, 690-742 | Media and image fetches are parallel JS-bridge protocols; `_loadBytes`'s `ERROR:`-string branches are unreachable (handler delivers structured errors) — dead error handling invites wrong fixes | medium | M |
| ARCH-09 | download_repository.dart:878, 925, 788, 797 | Sentinel-by-string control flow (`error.message == 'Download paused'`) and catch-all mapping unknown errors to `StorageException('Download failed')` | medium | M |
| ARCH-10 | download_repository.dart:344-365 | `resume` on a live downloading run flips state to `queued` (guard only covers `queued`): UI shows Queued under an active run; re-admission window on odd exits — N21 residual | medium | S |
| ARCH-11 | pahe_http_client.dart:57-63, animepahe_parser.dart:130, animepahe_repository.dart:50, download_series_group.dart:27 + more | Kwik TLD list x3, site host list x2, hardcoded `animepahe.pw` URLs x4, qualityLabel-to-int parsing x3 | medium | S |
| ARCH-12 | segment_store.dart:223-240 via download_repository.dart:854, 904 | `missingOrCorrupt` re-reads and re-hashes every recorded segment; called at run start AND run end (= PERF-03) | medium | M |
| ARCH-13 | test/ | Highest-risk behavior with zero coverage: WebViewFetchTransport (0 tests), HTTP single-attempt boundary, parser live shape, config-rebuild lifecycle | medium | M |
| ARCH-14 | errors.dart:33, download_task.dart:82, kwik_extractor.dart:110, pahe_transport.dart:33 | Dead code: `ClearanceExpiredException`, `runGeneration` (persisted, never written), `ensureExtractable` (test-only), `DioTransport` (unused) | low | S |
| ARCH-15 | network_providers.dart:48, search_providers.dart:57-77, download_repository.dart:225-244 | Provider/controller smells: search-cache TTL read-snapshot (N33 sibling), `SearchQueryController` lacks the generic catch-all its siblings have, `watchTask` inner subscription leak (N24 refinement) | low | S |

### ARCH-02 — Parser/live-API parity: `anime` object gone, dub discovery dead, fixtures enshrine the stale shape

- **Symptom:** With the live `m=release` payload (items: id, anime_id,
  episode, episode2, edition, title, snapshot, disc, audio, duration,
  session, filler, created_at; **no top-level `anime`**), every
  `fetchAnime` falls back to a placeholder. `_discoverSessions` then
  always returns `[ownId]`, so `_variantSessions` is never populated, the
  merge loop is dead, and DUB episodes of a split-session series are
  unreachable from the SUB page in batch flows (only the single-episode
  `availableAudio` probe still finds dub). No test fails because the
  fixtures contain the old shape.
- **Evidence:** `animepahe_parser.dart:60-67` — `final animeJson =
  json['anime']; ... : fallbackAnime;`. Placeholder:
  `animepahe_repository.dart:251-255` — `title: 'Anime $sessionId'`.
  Discovery bail-out: `:199` — `if (title.isEmpty || title ==
  _normalizeTitle('Anime $ownId')) { return [ownId]; }`. Dead machinery:
  `_variantSessions`/`_merge` (`:66-67`, `:118-135`, `:224-243`).
  Fixtures pin the ghost shape: `test/data/animepahe_parser_test.dart:55-63`,
  `test/data/animepahe_repository_test.dart:89`. Also `_detailFrom`
  (`:265`) only throws on empty releases when `currentPage !=
  requestedPage` — a shape drift that empties page 1 surfaces as a silent
  "0 releases" screen.
- **Corroboration:** The live response shape was independently captured
  via FlareSolverr during the 2026-10-31 pagination diagnosis
  (`/api?m=release...` top-level keys: current_page, data, from,
  last_page, next_page_url, per_page, prev_page_url, to, total — no
  `anime`).
- **Required fix:** (1) Stop relying on `json['anime']`: drive
  `_discoverSessions` off a real title source (pass a `titleHint` from
  the detail screen, which already has the true title from search), or
  accept the placeholder explicitly. (2) Add a drift tripwire: page-1
  200-JSON body with zero parsed releases throws `ParseException`.
  (3) Replace fixtures with a captured live body (no `anime` key) plus a
  legacy-shape fixture.
- **Verification:** Parser test without `anime` yields releases with
  explicit placeholder handling; `_discoverSessions` test with a title
  hint proves variant discovery works again; empty-data 200 body throws.
- **Risk/effort:** M. Title-hint plumbing touches controller and
  repository signatures.

### ARCH-03 — HTTP retry boundary bug: single-attempt requests sleep uncapped and lose the original error

- **Symptom:** `getBytes` (segments, keys, proxy fetches) is documented
  single-attempt (`maxAttempts: 1`, decision D5/D-15). For any retryable
  failure — 429, 5xx, or connection error (null status is retryable,
  `pahe_http_client.dart:280-285`) — the loop does not break (`1 !=
  retry.attempts` default 5), executes `await _sleep(_retryAfter(error)
  ?? backoff)` — an uncapped, non-cancellable sleep that ignores the
  segment downloader's CancelToken — then throws
  `NetworkException('Request failed', cause: null)`. A rate-limited CDN
  can stall one segment fetch for the full Retry-After while holding a
  media slot; `autoRetry=false` still pays one sleep per segment (D-15's
  original complaint, partially surviving its "fixed" verdict).
- **Evidence:** `pahe_http_client.dart:220` — `final attempts =
  maxAttempts ?? retry.attempts;`; `:206` — `maxAttempts: 1`; `:266` —
  `if (!_isRetryable(status) || attempt == retry.attempts) {` (field, not
  local); sleep `:270-272`; final throw `:275-277` with `lastError` still
  null on this path. Also affects the HLS proxy fetch closure
  (`stream_providers.dart:19-31`).
- **Required fix:** `attempt == attempts`; set `lastError` before any
  non-break sleep path; cap retry-after at `RetryPolicy.maxDelay`; route
  the sleep through a cancellable delay threaded from the caller.
- **Verification:** `pahe_http_client_test.dart`: (a) `getBytes` against
  a 500-faking transport asserts exactly one attempt, capped/no sleep,
  and the thrown error carries `HTTP 500`; (b) 429 with
  `Retry-After: 3600` and an instant injected sleep asserts the cap.
- **Risk/effort:** S. The cap is a policy choice to record in the
  evidence doc.

### ARCH-04 — Handoff §5.1 split never executed; concrete extraction seams

- **Symptom:** `download_repository.dart` (1206 lines) mixes facade,
  scheduler, runner, persistence, segment policy and assembly. Every
  lifecycle fix (ARCH-01, ARCH-09, ARCH-10) is harder than it should be
  because state transitions, scheduling and IO share one mutable
  namespace (`_tasks`, `_runtime`, `_stores`). `nextSequenceFromTasks` is
  public test-only API (`:542`).
- **Evidence:** facade+streams (`:194-244`, `:248-547`), scheduler
  (`:570-647`), run/resolve (`:649-744`), segment policy (`:847-965`),
  assembly/publish (`:979-1112`), state helpers (`:1138-1148`), runtime
  model (`:1162-1184`), fingerprint extension (`:1188-1206`).
- **Required fix (seams, minimal surface):**
  1. `TaskStateStore` — owns `_tasks`, sorting, `_preferCanonical`,
     `_persist`. Public: `tasks`, `get(id)`, `put`, `remove`, `save()`,
     `load()`. Makes ARCH-01's fix mechanical and INV-S8 testable alone.
  2. `DownloadScheduler` — `schedule()`, `_admitRunnable`,
     `_activeRuns`, `_prefetchResolutions` (`:574-647`). Public:
     `schedule()`, `activeRuns`, `bind(store, runner)`.
  3. `TaskRunner` — `_runTask`, `_ensureResolution`, `_resolve`,
     `_downloadSegments`, `_downloadSegment`, `_cancellableDelay`
     (`:663-965`). Public: `run(RunToken)`. Home of ARCH-09's typed stop
     signal.
  4. `OutputAssembler` — `_assemble`, `_ownerOf`, `_sanitize`,
     `_publishPoster` (`:979-1112`, `:1155-1159`). Public: `assemble(...)`.
     Naming policy (D7) gets its own test seam.
  Dependency direction per handoff: facade → scheduler/runner →
  store/engine; UI unchanged.
- **Verification:** Behavior-preserving; the existing repository tests
  must pass unchanged, plus one test per seam boundary.
- **Risk/effort:** L, incremental — one extraction per commit with green
  analyze/test.

### ARCH-05 — Episode identity ignores `edition`/`episode2`/`disc`; fractional numbers collide

- **Symptom:** Two editions of the same episode number collapse: the
  second `enqueue` returns `alreadyPresent` / "already downloaded at
  1080p" though it is a different file; `visibleReleases` dedupes by
  number; `_merge`'s seen-key `number:audio` collapses; a 7.5-style
  episode rounds to 7 and collides with episode 7.
- **Evidence:** `animepahe_parser.dart:100` — `_num(item['episode'])`;
  `:113` — `number.round()`; live keys `episode2`, `edition`, `disc`,
  `filler`, `duration` never read. Collision surfaces:
  `download_task.dart:179` (`'$animeSessionId:$episodeNumber:${audio.name}'`),
  `anime_detail_providers.dart:42-48`, `anime_detail_screen.dart:769-791`,
  `animepahe_repository.dart:227-231`.
- **Required fix:** Carry `edition` (and non-integer `episode2`) into
  `AnimeRelease`; include in `buildDedupeKey` and grouping. Treat the key
  format change as a registry migration (legacy rows keep old keys; INV-S15).
- **Verification:** Parser test: two editions of episode 1 → two dedupe
  keys; repository test: enqueueing both does not return `alreadyPresent`.
- **Risk/effort:** M.

### ARCH-06 — Four title normalizers with divergent semantics

- **Symptom:** The same series can group differently in Downloads than it
  matches in Watchlist/relink/discovery; punctuation variants defeat the
  relink fallback and the saved badge.
- **Evidence:** `animepahe_repository.dart:216-222` (strip non-word) ==
  `watchlist_providers.dart:146-152`; `download_series_group.dart:57-60`
  (lowercase+collapse only); `watchlist_entry.dart:9` (raw
  toLowerCase) used by `matches` (`:14-17`).
- **Required fix:** One `TitleKey.normalize(String)` in `lib/domain/`
  (the punctuation-stripping variant; matches the relink contract), used
  by all four sites.
- **Verification:** Normalization unit tests; relink and grouping suites
  stay green.
- **Risk/effort:** S.

### ARCH-07 — Atomic-write pattern re-implemented four times; watchlist still has the fixed-name race

- **Symptom:** Three different temp-token schemes; the weakest is still
  racy: two overlapping watchlist mutations can interleave write/rename
  on the fixed `watchlist.json.tmp`.
- **Evidence:** `watchlist_repository.dart:54` — fixed `.tmp`;
  `config_repository.dart:78` — timestamp-only token (same-microsecond
  collision possible; `ConfigController.update` is not serialized);
  `task_registry.dart:107` and `segment_store.dart:186` — duplicated
  byte-identical `_tempToken()` (`:124-128` == `:307-311`).
- **Required fix:** One `atomicWrite(File target, String payload,
  {beforeRename})` in `lib/data/storage/` owning directory creation,
  unique token, flush, debug seam, rename; all four call sites migrate.
- **Verification:** Concurrency test: 50 parallel saves → final content
  is one complete snapshot; existing per-repo tests green.
- **Risk/effort:** S.

### ARCH-08 — Transport: parallel image/bytes protocols with unreachable error branches

- **Symptom:** `_loadBytes`'s `ERROR: HTTP n` / `ERROR:`-string branches
  (`:221-238`) can never fire — the media handler delivers structured
  `DioException`s (`:706-742`); meanwhile the image path
  (`:324-374`, `:690-704`) is a second, different protocol (single
  completer field instead of id-keyed pending map, serial-only). A future
  media-error fix would patch the dead branch; the image path can never
  go concurrent without unification. `getImageBytes` is also outside
  `PaheTransport`, coupling `PosterLoader` to the WebView
  implementation.
- **Required fix:** Delete the dead branches; lift the image path onto
  the id-keyed pending map with the same status handling; add an
  `ImageTransport` seam (or extend `PaheTransport`).
- **Verification:** Handler-level tests fed synthetic args, before and
  after (paths currently have zero tests — see ARCH-13).
- **Risk/effort:** M.

### ARCH-09 — Sentinel-by-string errors and lossy catch-all failure mapping

- **Symptom:** Pause inside the segment loop is signalled by throwing
  `NetworkException('Download paused')` and detected by comparing
  `error.message == 'Download paused'` — editing either string silently
  turns user pauses into failed-segment records (the N11 bug class).
  The final catch-all maps every non-AppException to
  `StorageException('Download failed')`; the UI shows a generic message
  and the cause is never logged.
- **Evidence:** `download_repository.dart:878`, `:925`, `:788`,
  `:797-802`.
- **Required fix:** Private `RunStopped` exception thrown/caught instead
  of the sentinel; in the catch-all, log error + stackTrace and include
  `error.runtimeType` in `lastError`.
- **Verification:** Existing D-03 test plus a new pause-during-segment
  test asserting zero `SegmentState.failed` records after the sentinel
  rename.
- **Risk/effort:** M.

### ARCH-10 — `resume` on a live run flips state to queued (N21 residual)

- **Symptom:** Resume on a task whose run is actively downloading passes
  the guard (only `queued` is refused) and sets state `queued` while the
  run continues: UI shows "Queued" with ticking progress, and any run
  exit that misses a terminal state re-admits a second full run.
- **Evidence:** `download_repository.dart:358` — `if (runtime.running &&
  task.state == TaskState.queued) return;`; `:359-363` unconditionally
  set `queued`.
- **Required fix:** `if (runtime.running && task.isRunnable) return;`.
- **Verification:** Resume during a gated active download: state stays
  `downloading`, exactly one run completes, no duplicate output.
- **Risk/effort:** S.

### ARCH-11 — Host allowlists, hardcoded hosts and quality parsing duplicated

- **Symptom:** Adding a TLD or mirror means editing up to nine places;
  misses are silent (a new kwik TLD passes the parser regex but 403s in
  the client's scoping; an unrecognized site host stops invalidating
  clearance on 403). The HTTP client hardcodes `Origin:
  https://animepahe.pw` even when `_activeHost` is `.com`/`.org`.
- **Evidence:** Kwik TLDs: `animepahe_parser.dart:130-133`,
  `animepahe_repository.dart:50-53`, `pahe_http_client.dart:61-63`. Site
  hosts: `pahe_http_client.dart:57-59` vs `animepahe_repository.dart:46-47`.
  Hardcoded `animepahe.pw`: `challenge_detection.dart:1`,
  `pahe_http_client.dart:80-81`, `download_series_group.dart:27`,
  `pahe_http_client.dart:73`. Quality parsing x3:
  `download_repository.dart:697-700`, `hls_engine.dart:153-157`,
  `anime_detail_screen.dart:496-498`.
- **Required fix:** `lib/domain/hosts.dart` with `kSiteHosts`,
  `kKwikTlds`, the two patterns, `kTargetUrl`; `qualityFromLabel(String)`
  beside it. `_activeHost` flows into Origin/Referer (or drop them — the
  WebView transport adds its own).
- **Verification:** Pure refactor; add one test asserting `.com` requests
  carry a matching Origin.
- **Risk/effort:** S.

### ARCH-12 — `missingOrCorrupt` re-hashes the whole episode twice per run (= PERF-03)

- **Symptom/Evidence:** See PERF-03. Structure agent severity: medium;
  performance agent: high (main-isolate stall is the user-visible part).
- **Required fix:** End-of-run completeness check (all indices present as
  done + file exists, no hashing); hashing variant reserved for
  resume-entry only.
- **Risk/effort:** M.

### ARCH-13 — Test coverage gaps ranked by risk

- **Symptom:** The riskiest components change blind.
- **Evidence (absence):**
  1. `WebViewFetchTransport`: zero tests. Gate tests: slot cap/transfer
     under parallel `getBytes`, `_reset` completing pending completers,
     `_ensureWebView` UA-change reset policy.
  2. `PaheHttpClient` single-attempt boundary (ARCH-03's bug is invisible
     to the suite — the 429 test only exercises the 5-attempt path).
  3. Parser fixtures vs live shape (ARCH-02): both fixtures pin the ghost
     `anime` object.
  4. Repository rebuild lifecycle (ARCH-01): no test instantiates
     `downloadRepositoryProvider` against changing config.
  5. `HlsProxyServer` range edge cases untested (N15/N16/N17 deferred
     tests remain open).
- **Required fix:** Prioritize 1-3; each is a single test file.
- **Risk/effort:** M across the set.

### ARCH-14 — Dead code cluster

- **Symptom:** Misleading surfaces suggesting behavior that does not
  exist.
- **Evidence:** `errors.dart:33-35` — `ClearanceExpiredException` never
  thrown/caught. `download_task.dart:82,134,165,215,236,260` —
  `runGeneration` parsed/persisted/copied, never assigned. 
  `kwik_extractor.dart:110-117` — `ensureExtractable` referenced only by
  its own test. `pahe_transport.dart:33-78` — `DioTransport` never
  constructed. Plus ARCH-08's dead branches.
- **Required fix:** Delete `ClearanceExpiredException` and `DioTransport`;
  write `runGeneration` in `beginRun` (genuinely useful diagnostics) or
  delete it; fold or remove `ensureExtractable`.
- **Risk/effort:** S.

### ARCH-15 — Provider/controller smells

- **Symptom:** Inconsistent hardening across siblings.
- **Evidence:** `network_providers.dart:45-51` — search-cache TTL frozen
  via `ref.read` at first access (N33's shape in a second provider; TTL
  changes never apply until restart). `search_providers.dart:57-77` —
  `_run` has no generic catch, unlike its sibling
  (`anime_detail_providers.dart:142-149`). `download_repository.dart:225-244`
  — `watchTask` inner subscription leak (PERF-12). `:542` —
  `nextSequenceFromTasks` is public test-only API.
- **Required fix:** Live TTL closure (mirror `clearanceTtl` at
  `network_providers.dart:21-24`); add the catch-all; store/cancel the
  inner subscription; make `nextSequenceFromTasks` private (moves into
  TaskStateStore in ARCH-04).
- **Risk/effort:** S.

---

## D. Merged fix-round priority order (P6.5)

Baselines first: record the handoff §8.4 measurement set (UI rebuild
count, main-isolate blocked time, peak RSS via `dumpsys meminfo`,
manifest-write count, resume-scan wall clock) before touching anything,
so every fix has a before/after number.

1. **PERF-01 / ARCH-01** — user-triggerable silent data loss; one-line
   watch change + non-destructive dispose + slider `onChangeEnd`.
2. **ARCH-03** — correctness bug inside a shipped "fixed" defect; uncapped
   sleep + swallowed error on every media path.
3. **ARCH-02** — dub discovery is dead while tests claim health; parser
   drift tripwire + captured fixtures + title hint.
4. **ARCH-10** — resume-on-live-run state truth (S).
5. **PERF-07 + PERF-08** — the D-16 pair: throttle emissions, hoist the
   notification fast path, select per-row providers.
6. **PERF-03 / ARCH-12** — kill the post-flight full re-hash; move the
   pre-flight off the UI isolate.
7. **PERF-04, PERF-05, PERF-06** — per-segment CPU off-isolate, bridge
   memory, manifest coalescing (measure each; isolate moves need numbers).
8. **PERF-02** — site-request starvation during downloads; minimal signal
   + reserved-slot change to the transport.
9. **ARCH-13 (items 1-3)** — transport, HTTP boundary, parser-shape
   tests; guard fixes 1-3 against regression.
10. **ARCH-07 + ARCH-06** — shared `atomicWrite` + `TitleKey` primitives.
11. **PERF-09, ARCH-05** — `enqueueMany`; edition-aware identity with key
    migration.
12. **ARCH-04** — the §5.1 extraction, sequenced last so the seams
    incorporate the corrected lifecycle rules.
13. **ARCH-09, ARCH-08, ARCH-11** — fold into the runner/transport/host
    work where natural.
14. **PERF-10, PERF-11, PERF-12, ARCH-14, ARCH-15** — cheap polish,
    batched.

Ship gate for the round: analyze zero, full suite green, measured
before/after numbers for every optimization claim, device verification on
the TECNO KL6, then release as v1.1.0 (with the signing-identity decision
made before that release).

---

## E. Non-findings (healthy areas — do not re-audit)

Both agents verified the following as sound: TaskRegistry writer queue
(coalescing, backup, versioning); SegmentStore fencing and synchronous
manifest snapshots (INV-S9); RunToken generation discipline (INV-S12
genuinely enforced); `watchTasks` sync-attach construction;
`DownloadTask.tryParse` per-row hardening (N1); notification service
serialized ops + trailing debounce (N7/N30); cold-start provider order
(config gates the shell, so the PERF-01 rebuild does not occur at first
launch); Kwik unpacker bounds; ExternalPlayer URI guards; `_parseRange`
clamping; watchlist relink UI try/finally; scheduler microtask
coalescing; clearance memoization (per-segment `_clearance.current()` is
a memory read); `_persist` is transition-scoped, not per-segment;
PosterLoader in-flight dedupe; remux already off the main isolate
(remaining copy amplification = known D-17).

Known-deferred items reconfirmed at current lines, not re-derived: D-05
(`_withMediaSlot` still FIFO first-come), D-16 (refined as PERF-07/08),
D-17 (reconfirmed at `download_repository.dart:988-992`), N15-N17
(proxy races/cache/range at `hls_proxy.dart`), N33 (superseded by
PERF-01 — the deferred item's current state is the overshoot).
