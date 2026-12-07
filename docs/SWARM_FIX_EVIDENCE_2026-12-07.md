# Swarm Fix Evidence — 2026-12-07

Fix round for the 4-agent TAM audit (Stage 4 correctness ×2, Stage 5 design,
architecture/state/build). 79 findings + build notes + spec drift.
Sequencing per TAM: correctness → network → state → design → build/docs.
Every fix landed with `flutter analyze` clean after its batch.

## Gates (final tree)

- `flutter analyze` → `No issues found!`
- `flutter test` → `+217: All tests passed!` (194 before this round, +23 new)
- `flutter build apk --debug --target-platform android-arm64` → built (118 MB)
- `flutter build apk --release --target-platform android-arm64` → built
  (24.1 MB). First release attempt failed transiently under the dev-host
  1.25 GB Gradle heap cap; immediate retry passed. Pre-existing warnings:
  flutter_secure_storage/shared_preferences_android want compileSdk 36
  (project pins 35 per spec NFR-7.1 — left as-is, warnings only).
- Gradle daemon killed after builds (user instruction; verified none running).
- No device attached (`adb devices` empty): device verification remains an
  open loop (see below).
- Secret audit: `git ls-files` shows no key.properties/keystore/secret files;
  diff touches only source, tests, manifest/styles, CI, spec/README/AGENTS,
  and this doc.

## Disposition by finding

### Downloads/storage (C1) — all fixed

- C1-01 enqueue serialized through a chain (`_enqueueOneLocked`); test:
  concurrent enqueues create one task.
- C1-02 dedupe scans ALL library matches: completed wins over failed/active;
  restore consolidates by library key too. Test: completed rotated copy wins.
- C1-03 edition in output filename (`E001 - SUB (Director).mp4`) and in the
  MediaStore probe; test asserts the editioned name.
- C1-04 completion notifications seeded silently from the first snapshot.
- C1-05 `DownloadTask.tryParse`/`SegmentRecord.tryParse` fully type-checked +
  per-row quarantine in `TaskRegistry.loadState`. Tests: task_registry_test.
- C1-06 file-based remux: segments read + MP4 written inside the isolate
  (no whole-episode copies across boundaries or on the main isolate).
  PARTIAL by necessity: `lm_video_download.remuxTsToMp4` is still
  bytes-in-memory inside the isolate; a vendored streaming remuxer is the
  remaining step if device RAM still binds on very long episodes.
- C1-07 prefetch results generation-tagged; identity-guarded clearing;
  generation bumped on reactivate/resume/retry.
- C1-08 auto-retry deadline persisted (`retryAfter` on the task, in
  tasks.json); restore and resumeAll re-arm. Fresh failures sleep the exact
  backoff; re-arms compute from the persisted deadline.
- C1-09 first root-cause segment error preserved (disk-full no longer masquerades
  as network; StorageException is non-transient for retry classification).
- C1-10 configured-but-failed publish now throws StorageException with the
  segment store intact for retry instead of completing against staging.
- C1-11 native `findExistingMedia` filters `IS_PENDING=0 AND SIZE>0`; failed
  copies delete their pending row; restore/validateOutputs verify content://
  outputs resolve to the recorded URI (both editioned and legacy names).
- C1-12 delete persists removal before destructive cleanup.
- C1-13 validateOutputs re-reads the task before writing (no resurrection).
- C1-14 dispose awaits tracked runs (and prefetches) before returning.
- C1-15 `ensureRunning`/`_push` return confirmed success; the provider marks
  the service running only on success and retries on the next emission.
- C1-16 presentation badge index + tile lookup keyed by library identity
  (`DownloadTask.buildLibraryKey`, shared with the repository).
- C1-17 unknown-owner existing files count as collisions (suffix, never
  overwrite); ownership sidecar is written BEFORE the rename.
- C1-18 fatal (challenge) segment error stops siblings starting new segments.
- C1-19 completion persists before best-effort temp cleanup; cleanup/persist
  failures no longer flip a valid download to failed.
- C1-20 restore-time orphan segment-store sweep; publish rollback removes the
  staging file + sidecar; `atomicWrite` cleans its temp on failure; delete
  removes the `.owner` sidecar.
- C1-21 `clearOutputPath` in copyWith; reactivation and own-publish clear
  stale borrowed/output flags.
- C1-22 AES key cache bounded (32, FIFO), keyed by URI+referer, evicted on
  decrypt failure and bad key length.
- C1-23 legacy manifests are stamped with the current fingerprint on first
  verified reuse. The 250 ms manifest-coalesce kill window is retained
  deliberately (≤1 segment re-download per worker; pause/complete flush) —
  documented tradeoff, integrity-safe.
- C1-24 series-group representative (session/title/poster) derives from the
  newest task only.

### Network/streaming (C2) — all fixed (C2-12 in the previous round)

- C2-01 proxy generation counter: stale refreshes cannot adopt into a new
  stream; identity-guarded `_resolving` clearing; per-request cancel capture.
- C2-02 `_reset()` flushes media waiters, zeroes in-flight count, completes
  the drain completer. Media-slot waits now time out (and de-queue) instead
  of parking forever.
- C2-03 linked per-request cancel tokens (timeout actually cancels the
  transport fetch); one 45 s overall refresh deadline covering resolver +
  playlist scan; a timed-out raw resolve is tracked until it really
  finishes and never overlapped.
- C2-04 `_freshUrisByPath` collects `URI="..."` attributes (AES key routes
  refresh too). Test: key token rotates on re-resolve.
- C2-05 `_raceCancel` on the site/media/image evaluates, page loads and
  navigation; pending completers complete as cancelled immediately;
  retry sleeps race the cancel token.
- C2-06 Dio fallback gets connect/send/receive timeouts (15 s/60 s/60 s).
- C2-07 empty-payload and media-challenge adapter errors map to
  HlsFetchException(403) so proxy recovery engages.
- C2-08 StreamInfo TTL 1 h → 90 s (CDN tokens ~60 s).
- C2-09 proxy request log no longer prints the token path; `_toAppException`
  strips query strings (signed tokens) from messages that reach logs.
- C2-10 challenge detection: strong markers anywhere, weak phrases only in
  HTML bodies. Tests added.
- C2-11 search drift tripwire (all-invalid non-empty payload → ParseException).
- C2-13 non-forbidden media headers pass through to the JS fetch; UA mismatch
  vs the active WebView UA is logged (browser UA remains authoritative).
- C2-14 `RetryPolicy.overallTimeout` (default 3 min): attempts and sleeps are
  bounded by one wall-clock deadline. Test: deadline stops attempts < budget.
- C2-15 WebView init/reset serialized through `_initChain`.
- C2-16 refresh prunes routes the fresh playlists no longer contain.
- C2-17 suffix ranges longer than the body clamp to 0 and answer 206. Test.

### State/architecture (A4)

- A4-01 `WatchlistRepository.update` serialized transactions; service
  mutations go through the same chain (`mutateWatchlist` wiring); controller
  toggle/relink/toggleAutoDownload use it. Fallback chain for direct service
  construction (tests).
- A4-02 fixed in the previous feedback round (AppConfig audio inheritance);
  persisted-entry fallback now also honored/tested.
- A4-03 one shared relink lookup (`domain/watchlist_relink.dart`) for manual +
  auto relink; `_isDeadEntry` matches any error type's message (challenge
  excluded). Test: auto-relink rescans and queues.
- A4-04 one `sanitizeForPath` in `title_key.dart` used by repository library
  identity, folder naming, and the poster resolver.
- A4-05 title-only matching only for legacy-flagged entries (v1 migration
  marks them; relink clears the flag). Test.
- A4-06 poster resolver validates JPEG/PNG/GIF/WebP magic bytes. Tests.
- A4-07 manualCookie/manualUserAgent fields REMOVED from AppConfig entirely
  (legacy files load, keys dropped on next save, never re-serialized). Test.
- A4-08 ConfigController rolls back optimistic state on save failure and
  rethrows; Settings surfaces it via snackbar. Watchlist rollback kept.
- A4-09 watchlist + config quarantine corrupt files to `.corrupt` before any
  overwrite. Tests.
- A4-10 PARTIAL: `EnqueueOutcome`/`EnqueueStatus` moved to the domain layer
  (data file re-exports for compatibility). The §5.1 god-file split
  (download_repository 1706 lines, anime_detail_screen 1062) remains
  DEFERRED with the recorded reason in AGENTS.md (ARCH-04) — high regression
  risk without device coverage; not a defect.
- A4-11 controller resolves the check service live (bounded 10 s loader wait
  instead of a construction-time snapshot); Settings download-location tile
  now states "applies on next app restart".
- A4-12 PosterLoader byte-budgeted LRU (16 MB default, entry cap kept, hits
  refresh recency); local poster fallback roots resolved once; resolver
  provider selects only `outputDir`. Tests: byte-budget eviction.
- A4-13 summary carries `firstError`; counts come from actual enqueue
  outcomes; watchlist snackbar shows the cause.
- A4-14 recent-search mutations serialized; add/remove return the actually
  persisted list on write failure.
- A4-15 pending-episode intent persisted at enqueue (`pending` in the v2
  envelope), reconciled at the next check against task states. Test.
- A4-16 `TtlCache` bounded (256 default, eldest eviction); ttlOverride
  tested.
- A4-17 verified-good in the audit; no change.

### Design/UX (D3)

- D3-01 stream dialog cancellable (BusyDialog + CancelToken; cancel after
  start stops the session without opening a player).
- D3-02 "Use manual cookie instead" opens ManualClearanceScreen (challenge
  errors only), then retries on save.
- D3-03 search keeps previous results while loading (stale-while-revalidate).
  Test.
- D3-04 batch bar busy state: buttons disable, primary shows
  "Loading episodes…" spinner; double-tap cannot re-enter.
- D3-05 Range loads all pages first, validates inline (message shown),
  controllers disposed.
- D3-06 `_state()` watch only in build; handlers read. Config watched in
  build so labels refresh.
- D3-07 visible affordances: episode select-mode AppBar button; bookmark
  IconButton on search cards (long-press kept).
- D3-08 top-level provider errors use `ProviderErrorView` (friendly copy +
  working retry via provider invalidation) in app/downloads/settings.
- D3-09 DownloadSeriesScreen is a lazy ListView.builder (header items +
  tiles); grouping still recomputed per emission (cheap vs tile builds).
- D3-10 poster loading placeholder distinct from failure fallback;
  `semanticLabel` on inline images.
- D3-11 HomeShell re-validates outputs when the Downloads tab is selected
  (1-minute guard inside validateOutputs keeps it cheap).
- D3-12 watchlist Remove has snackbar + Undo; auto-check toggle confirms via
  snackbar; failures surface friendly messages.
- D3-13 manual clearance: confirm-before-clear (destructive styling),
  fields cleared after clear, catch-all resets the saving state.
- D3-14 shared `showConfirmDialog`: destructive confirms are error-colored
  (delete series/episode, cancel download, reset history, clear clearance).
- D3-15 fixed in the feedback round (About 1.2.4).
- D3-16 settings dropdowns padded to ≥48dp targets; location tile reads as
  informational with the restart note; config snapshot copies real JSON.
- D3-17 order tooltip names the resulting order; count label says episodes.
- D3-18 `showAppSnackBar` (hide-before-show) + `friendlyErrorMessage` adopted
  at the raw-error sites; light haptics on selection toggle and bookmark.
- D3-19 pagination spinner only while `loadingMore`.
- D3-20 PARTIAL: ConfirmDialog, BusyDialog and the snackbar helpers extracted
  to `app_feedback.dart` and adopted. Queue-menu item construction and
  header/meta-line widget dedup remain duplicated (logged taste/debt, low
  risk; not extracted in this round).
- D3-21 empty subtitles omitted; completed trailing button opens the episode
  action sheet instead of a dead disabled button.

### Build/CI/spec (B1–B6, D1–D11)

- B1 release builds without key.properties now emit a loud Gradle WARNING
  about debug signing (build still succeeds for the maintainer's documented
  flow; production signing remains the human gate).
- B2 CI actions SHA-pinned (checkout/setup-java/flutter-action/upload-artifact,
  versions in comments); `flutter pub get --enforce-lockfile`.
- B3 CI compiles the release APK (arm64) as a check step (not uploaded).
- B4 CI overrides the dev-host heap/worker caps for its workspace only.
- B5 the blanket `deprecated_member_use: ignore` was removed — verified a
  no-op on Flutter 3.41.7 (zero issues), so future SDK deprecations will
  surface instead of being pre-silenced.
- B6 dependency freshness remains intentionally frozen by the AGENTS.md
  toolchain pins (inappwebview/AGP 9 blocker) — no action, recorded.
- Spec drift D1–D11 corrected where factual (framework pin, removed
  dependencies, manifest summary, Anime.audio, provider inventory, §14.1
  test reality, §15 flavors/signing, storage export path), with pointers
  where amendments supersede body text. Revision table gained row 1.3.

## Open loops

- No device attached this round: Android 12 nav-bar color, notification
  shade icon during download, Next/VLC streaming without mpv, live DUB
  download, watchlist pending-reconcile on hardware, and the C1-06 memory
  behavior on long episodes still need device passes.
- C1-06 remainder: the package remuxer still holds the whole TS+MP4 in the
  isolate; vendoring a streaming remux is the follow-up if RAM still binds.
- A4-10/D3-20 structural debt (god-files, remaining duplicated menu/header
  widgets) deferred with reasons above.
- Release signing-key ceremony, version bump, tag, and push remain human
  gates (nothing pushed by this round).
