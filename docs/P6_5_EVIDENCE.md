# P6.5 Optimization Round Evidence

Date: 2026-10-31
Input: `docs/OPTIMIZATION_SWARM_2026-10-31.md` (27 findings from two
read-only subagents)
Parent: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended)
Branch: `main`

## Scope

"Fix all" round over the swarm register, minus the two findings below.
26 of 27 findings addressed in code; device verification of the
transport-family changes is pending (phone not connected during the
round) and listed under open loops.

## Fixed (by finding)

| Finding | Fix |
| :--- | :--- |
| PERF-01 / ARCH-01 (critical, both agents) | `downloadRepositoryProvider` reads config once (`ref.read` of the loaded value); `dispose()` no longer deletes segment stores (restore reconciles them; cancel/delete remove their own stores); `_SliderTile` commits on `onChangeEnd` so a slider sweep is one save. Structural paths (outputDir, publish target) now require an app restart — recorded in README and the settings screen. |
| ARCH-03 | `_withRetry` compares `attempt >= attempts` (was the default policy field, so single-attempt media requests never broke correctly); `lastError` recorded on every failure path (previously a null-cause `NetworkException`); Retry-After capped at `RetryPolicy.maxDelay`; post-sleep cancel check threaded into `getBytes`. |
| ARCH-02 | `fetchAnime` accepts a `titleHint`; the detail controller passes the real search title (family key is now a `sessionId`/`titleHint` record); `_discoverSessions` uses it because the live release API no longer returns an `anime` block (captured via FlareSolverr 2026-10-31, corroborated by the swarm). Drift tripwire: a 200 body with unparseable `data` items throws `ParseException`; `ParseException` is host-independent and no longer swallowed by host rotation. Parser fixtures updated to the live shape plus a legacy-shape test. |
| ARCH-10 | `resume` refuses when `runtime.running && task.isRunnable` (was `queued` only) — no more "Queued" under ticking progress. |
| ARCH-09 | `_RunStopped` internal exception replaces the `'Download paused'` string sentinel; the run's catch-all logs `runtimeType`/error/stack via `debugPrint` and puts the class in `lastError`. |
| PERF-07 | `_updateProgress` throttled to ~4 Hz per task (state transitions still emit immediately); provider subscription short-circuits unchanged aggregate text before the `isRunningService` method-channel call. |
| PERF-08 | Episode tiles watch `downloadTaskIndexProvider.select((index) => index[key])` — a tile rebuilds only when one of its own tasks changes. Group screens intentionally keep O(n) grouping (n = task count, cheap). |
| PERF-03 / ARCH-12 | End-of-run gate switched from a full read+SHA-256 pass (`missingOrCorrupt`) to the checksum-free `SegmentStore.incompleteIndices` (existence + done records). The hashing variant remains for resume-entry only (FR-6.3/6.4). Pre-flight isolate move deferred with the isolate-spawn finding below. |
| PERF-06 | Manifest writes coalesced at the call site to ~4 Hz per task with a durable flush before the completeness gate; a crash inside the window costs at most one re-downloaded segment per worker. |
| PERF-04 | AES-128 decrypt runs in `Isolate.run` via top-level `decryptSegmentInIsolate` (pointycastle AES-CBC was ~100-400 ms per multi-MB segment on the UI isolate). Implementation note: the first attempt wrapped the decrypt in an instance-method closure, which implicitly captured `this` (and the unsendable key cache) and failed to spawn — the top-level function carries only sendable primitives. The write-time SHA-256 stays on the main isolate (~tens of ms); measure before moving it. |
| PERF-05 | `_bytesScript`/`_imageScript` use `response.blob()` + `FileReader.readAsDataURL` instead of the O(n) `binary +=` string + `btoa` (several fewer full-size copies per segment on both heaps). Same wire protocol. Device verification pending. |
| PERF-02 | `_returnToSite` waits on a drain signal (Completer completed when the in-flight media count reaches zero) instead of a 50ms poll that never fired under a saturated queue; while a site request or image load holds a "site turn", new media admissions pause so the wave can drain and the WebView origin ping-pong is bounded. Device verification pending. |
| PERF-09 | `enqueueMany` persists/emits/schedules once per batch; `_queueSelected` and `_queueMany` migrated. Regression test counts exactly one registry save for a 3-item batch. |
| PERF-10 | `restore()` records its validation; `validateOutputs({force})` skips the stat pass within 60s unless forced. Pull-to-refresh forces. |
| PERF-11 | `AnimePoster` decodes with `cacheWidth: 480`. |
| PERF-12 | `watchTask` stores and cancels its inner broadcast subscription in `onCancel`. |
| ARCH-06 | `normalizeTitleKey` in `lib/domain/title_key.dart`; the four divergent normalizers (repository, watchlist controller, series grouping, watchlist entry) now share it. |
| ARCH-07 | `atomicWrite` in `lib/data/storage/atomic_write.dart`; config, watchlist (fixed-name `.tmp` race closed), task registry and segment store manifest migrated. The registry/manifest `debugBeforeRename` test seams are preserved through `beforeRename`. |
| ARCH-11 | `lib/domain/hosts.dart`: `kSiteHosts`, `kwikHostPattern`, `kwikUrlPattern`, `kwikLinkPattern`, `kTargetUrl` (re-exported from `challenge_detection.dart`), `qualityFromLabel`. Kwik TLD list now single-sourced (was x3), site hosts x2, quality parsing x3. Host-dependence of the hardcoded `Origin` header left as-is (the WebView transport owns real headers; host rotation falls back to `.pw`). |
| ARCH-05 | `edition` carried through `AnimeRelease` → `DownloadTask` → `buildDedupeKey` → index keys → `_merge` seen-keys. Edition participates only when non-empty, so legacy registry rows keep their exact keys (no migration needed). Fractional `episode`/`episode2` handling remains intentionally unimplemented (no live sample; documented here rather than guessed). |
| ARCH-08 | Unreachable `ERROR:`-string branches removed from `_loadBytes`; `_handleImageResult` unified with the media handler's structured status protocol; `getImageBytes` added to `PaheTransport` so `PosterLoader` depends on the abstraction. |
| ARCH-14 | Deleted: `ClearanceExpiredException`, `DioTransport`, `ensureExtractable` (+ its test). `runGeneration` is now written on admission (was parsed/persisted but never assigned). |
| ARCH-15 | Search-cache TTL read live through `TtlCache.ttlOverride` (was frozen at first access); `SearchQueryController._run` gained the catch-all its siblings have; `nextSequenceFromTasks` reviewed — left public (used by restore; renaming deferred with ARCH-04). |
| ARCH-13 (partial) | Added: single-attempt boundary tests, Retry-After cap test, dispose-preserves-stores test, resume-during-active-run test, enqueueMany save-count test, parser live-shape + legacy-shape tests, drift-tripwire test. Transport tests still absent (see open loops). |

## Deferred with reason

- **ARCH-04 (§5.1 component split)** — deferred, not forgotten. The swarm
  itself sequenced it last ("L, incremental") so the corrected lifecycle
  rules land first. This round changed 26 behaviors across the same
  1,200-line file; extracting four classes on top, without a connected
  device to verify interleavings, maximizes regression risk for zero
  user-visible gain. Recommended as its own follow-up round with the
  green 145-test suite as the safety net.
- **PERF-03 pre-flight isolate move** — the spawn failure found in PERF-04
  (instance-method closures capture `this`) applies here too;
  `missingOrCorrupt` touches instance state (`taskDirectory`,
  `segmentFile`). Needs the same top-level-function treatment and a
  measurement first.

## Receipts

```text
flutter analyze
No issues found!

flutter test --concurrency=1
+145: All tests passed!   (baseline 139 + 6 new)

flutter build apk --release --target-platform android-arm64
Built build/app/outputs/flutter-apk/app-release.apk (23.7MB)
APK SHA-256: 0d70be3e900625317b2736728bc27c279071a630966f505e081e9da70c831c37
```

JS receipt (PERF-05): the new `_bytesScript`/`_imageScript` bodies pass
`node --check` syntax validation (Node v22.23.4); runtime behavior verifies
on device.

Baseline before the round: analyzer clean, 139 tests (recorded at v1.0.1).

## Device verification (TECNO KL6, Android 14, serial 13283374B9002890)

Date: 2026-11-01, release APK `0d70be3e...`, installed over v1.0.1.
Cloudflare clearance had expired; the in-app challenge flow re-solved it
and search recovered — capture path intact.

| Flow | Result | Evidence |
| :--- | :--- | :--- |
| Search + posters through the new FileReader image bridge | PASS | `docs/evidence/pagination_fix/` sibling screenshots: 12_p65_search_ok.png (all posters render) |
| PERF-05: downloads through the blob/FileReader byte bridge | PASS | E001+E002 queued at 360p, both completed 146/146 segments in <60s; `E001 - SUB.mp4` 36,216,700 B, `E002 - SUB.mp4` 33,137,655 B + poster.jpg published to `Download/PaheBatcher/Fullmetal Alchemist/` |
| PERF-01: settings change during active downloads | PASS | With 4 tasks active, quality changed 360p→480p; tab stayed `4 active`, E004 continued 68→91/145 with pre-change state intact (pre-fix: dispose wiped every store) |
| PERF-02: browse during downloads | PASS | "Naruto" search returned results in ~10s with 4 downloads pulling segments (pre-fix: site requests froze behind the whole queue) |
| Retry/reactivate + resume | PASS | Failed tasks reactivated at preserved progress (E003 resumed 93/145, E004 91/145 kept) |
| Improved failure messages (ARCH-09) | PASS | Failed task showed the exact failing CDN URL instead of a generic message |
| D-14 service lifecycle | PASS | Foreground service stopped when the queue drained; notification gone |
| Concurrent CDN failures under load | observed | 2 of 4 concurrent tasks hit transient vault-*.uwucdn.top errors (same class as the P3.6 device round, single-retry-owner policy surfacing them honestly); retry recovered |

Cleanup: all 6 test tasks deleted via series delete; MediaStore MP4s
removed; the series' `poster.jpg` remained after delete (poster is not
task-owned — pre-existing minor gap, noted below) and was removed
manually. Storage restored to 12 GB free; settings restored (720p, SUB).

### New minor gap observed

- Series delete removes each task's MediaStore entry but not the series
  `poster.jpg` (the poster is published per-episode but owned by no
  task). Cosmetic orphan; candidate for the next hardening pass.

## Open loops

- mpv streaming through the proxy (PERF-02's streaming half) was not
  re-exercised this round; the proxy path is unchanged from P3 and the
  byte-bridge change it shares was verified by the download flows above.
- WebView transport unit coverage is still zero (ARCH-13 remainder).
- Performance numbers: the handoff §8.4 measurement set (manifest-write
  count, resume-scan wall clock, peak RSS, UI rebuild count, segment
  concurrency) still has no recorded baseline. This round's perf claims
  are code-derived, not profiled; run the measurement pass on device
  before claiming numbers.
- ARCH-04 component split (see deferred).
- Search TTL: `TtlCache.ttlOverride` applies per lookup; entries stored
  under the old TTL are re-evaluated with the new one (correct, cheap).
