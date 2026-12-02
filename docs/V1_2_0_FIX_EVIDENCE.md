# V1.2.0 Fix Evidence — 2026-12-01

Branch: fix/pbm-1.2.0-hardening-features (merged to main)
Owner: smolfiddle
Baseline: v1.1.2+5 @ c6fa700
Release: v1.2.0+6 (versionName 1.2.0, versionCode 6), arm64 debug and release

## Scope

Address the consolidated codebase review (three independent read-only
subagents + main-context read) plus the owner's requested features:

- C-1: a task that adopted another task's published file could delete it.
- H-1: the loopback proxy never re-resolved an expired CDN token (the ~60 s
  stream stop and seek failure).
- H-2: a small admission window let a media request slip in before the
  WebView site-turn drain.
- H-4: per-episode Retry released a queue-wide pause app-wide.
- FR-10.2/10.3: notification actions and a dismissible completion notification.
- Owner features: dismissible startup Cloudflare prompt, local poster with
  expand, cancellable active stream, watchlist check V1, release hygiene.

## Fixes

### Ownership (C-1)

`DownloadTask.borrowedOutput` records an adopted MediaStore URI. Deleting a
borrowing task no longer calls the native delete channel; an owned URI passes
`owner: taskId` and `MainActivity.deleteDownload` verifies MediaStore `TITLE`
before deleting. Same-task retries now delete only the exact owned entry
instead of every `LIKE "name%"` copy.

### Stream recovery (H-1)

`HlsProxyServer` accepts a `StreamResolver`. On a short error/HTML body from
an upstream segment it re-resolves the same episode once (coalesced across a
wave), rebinds routes by path identity, and retries with fresh headers so the
external player keeps the same local URL. `StreamSession` owns the resolver
request, replaces an old stream before starting a new one, and stops the proxy
and keep-alive service on cancel. An in-app banner shows the active stream with
a Stop button.

### Queue pause (H-4)

`_retryTasks` now re-queues as `paused` while the queue is held; `retryMany`
and `retryFailed` no longer clear `_queuePaused`. Per-episode Retry in the
series screen uses `retryMany([id])`. Explicit Resume still releases the hold.

### WebView drain (H-2)

`_loadPage` and `_loadImage` set `_siteWaiting` before the first `await`, so a
media request cannot be admitted between `_ensureWebView()` and the drain.

### Cookie scoping (C-2)

`cf_clearance` is attached only for AnimePahe site hosts, even on a Dio
fallback path.

### Watchlist check V1

Main spec 6.8/8.8 descope reversed with a dated 2026-12-01 amendment;
`docs/specs/watchlist_check_port.md` approved. v2 envelope with atomic v1→v2
migration, per-entry settings/history, a pure planner, foreground check
service (sequential, failure-isolated, pause-respecting, completion-history),
Check now UI, per-entry menu, and a result summary. Defaults: autoDownload
off, 6 h stale threshold, settings hidden/inherited.

### Other

Local `poster.jpg` preferred in all poster tiles with full-screen expand on
the detail hero; startup Cloudflare gate; foreground notification actions and
completion notification + monochrome icon; CI workflow; signing placeholder
(no secrets); tracked Gradle wrapper; non-tautological D-09 test.

## Verification receipts

```
$ flutter analyze
No issues found! (ran in 7.3s)

$ flutter test
00:18 +175: All tests passed!

$ flutter build apk --debug --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-debug.apk

$ flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (24.0MB)

$ tool/package_apk.sh debug arm64
dist/PaheBatcher-Mobile-v1.2.0-arm64-debug.apk

$ tool/package_apk.sh release arm64
dist/PaheBatcher-Mobile-v1.2.0-arm64-release.apk
```

Release SHA-256:
a268ad837ceaef0aa7750b3daf6d09061600218cb2737504fac8d8dcc1a587d1

Debug SHA-256:
d3d015b0263331524648ca2e10d31d3d7dab752dad647f07e42748678061992f

The release build OOMed twice on this host at the committed 1280m Gradle heap.
It was rebuilt successfully with a temporary 896m heap (gradle.properties
restored to 1280m afterwards, unmodified in the commit). Both APKs are
debug-signed: production signing remains a human gate.

New/updated tests: borrowed vs owned publish deletion, scoped retry under a
queue pause, proxy 403 re-resolve (including query-token carry-over),
non-site cookie scoping, watchlist v2 migration + settings/history round-trip,
planner matrix, watchlist check service (history on completion, backfill,
failure isolation, lastChecked unchanged on failure, reset), real D-09 reset
path (forces a re-run and asserts the fresh fingerprint), and a dismissible
startup-gate widget test.

### CI / tag status (2026-12-02 audit)

Tag `v1.2.0` points at `8ef3561`, whose CI run failed during the toolchain
upgrade cascade. The final CI green run is `46469974408` on `211d5b8`
(`fix: pin CI Flutter 3.41 and restore compatible Android toolchain`):
analyze, test, debug APK build and artifact upload all passed. The post-tag
diff is CI/tooling only (`analysis_options.yaml`, `.github/workflows/ci.yml`);
the released APK code is unaffected. No new release tag was cut for those
fixes.

## Post-release audit remediation (2026-12-02)

A four-subagent TAM audit found defects in the new v1.2.0 features. Fixed on
`fix/pbm-1.2.1-audit-remediation` and released as v1.2.1+7 (2026-12-02):

- Watchlist check recorded completion history only for paused tasks. It now
  records history for every newly queued/reactivated task, backfills
  already-present episodes, and leaves `lastCheckedAt` unchanged on failure.
  Auto-relink on a dead entry (port D12) is implemented.
- Legacy `file:` outputs no longer ignore the borrowed-output ownership flag.
- Local posters now read the actual library root (including configured
  `outputDir`); the staged poster is kept instead of deleted after publishing.
- Proxy re-resolve now carries the fresh CDN query token to retried segments.
- The proxy notifies `StreamSession` on auto-stop, so the banner cannot go
  stale; the proxy also notifies the app when the notification Stop is used.
- The site turn is now acquired before the first await in `_fetch`, and a
  woken media waiter re-checks it before starting work.
- Stream start is serialized and reuses an already-resolved stream (one WebView
  round trip instead of two); the stream notification has a Stop action using
  the brand icon.
- Watchlist tile shows last-checked, per-entry Check is guarded, spec document
  control / AGENTS.md / analysis_options are in sync; CI artifact upload is
  now `if-no-files-found: error`.

New/updated tests: watchlist check service (5 tests), real D-09 reset path,
token-bearing proxy re-resolve, dismissible startup gate, v1→v2 migration
write-on-load. Full suite: 182 tests pass, analyzer clean.

### v1.2.1 build receipts (2026-12-02)

```
$ flutter analyze
No issues found! (15.2s)

$ flutter test
00:26 +182: All tests passed!

$ flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (24.0MB)

$ tool/package_apk.sh debug arm64
dist/PaheBatcher-Mobile-v1.2.1-arm64-debug.apk

$ tool/package_apk.sh release arm64
dist/PaheBatcher-Mobile-v1.2.1-arm64-release.apk
```

Release SHA-256: 6fa21f0d446f348b18ffb032b9785ffa18f138954859a24c974a6945622b889d
Debug SHA-256: 23c8f089288b70be4367eebc92d8f7ca526eecc7b6c0868e195ce17e223fd106

Both builds used a temporary 896m Gradle heap; gradle.properties was restored
to 1280m and Gradle daemons stopped afterwards. No new release tag for the
v1.2.0 CI fixes; this v1.2.1 round is tagged separately.

### Seek failure fix (2026-12-02, branch fix/pbm-1.2.2-seek-recovery)

A four-subagent TAM audit traced "plays, stops on seek" to one primary defect:
a real CDN 403 is converted by the WebView media bridge into an exception
before any body is available, so the proxy's body-based `_looksExpired` was
never reached and its re-resolve was dead code — mpv received a bare 502 and
(`seg_max_retry=0`) stopped. Fixed:

- `HlsFetchException` carries the HTTP status; the stream provider converts
  `NetworkException('HTTP 403 ...')` into it, so a 403 is observable to the
  proxy. Status is now the primary expiry signal; the body heuristic is a
  secondary path with no length cutoff.
- `_fetchWithRecovery` re-resolves on 403/expiry and retries, bounded to two
  attempts; it looks routes up by their STABLE local path (not upstream path).
  A failed recovery returns a real 502 instead of serving HTML as media.
- Re-resolve re-fetches the fresh master + media playlists and adopts their
  **per-file** tokens by path, instead of stamping the master token on every
  route. Playlist cache is bounded (20 s) and refreshed on reload.
- Added seek-specific logs (method, Range, path, expiry detection, playlist
  refresh) for device verification. No tokens or cookies are logged.
- New tests: real 403 -> re-resolve recovery, per-file token + Range after
  expiry, and media-CDN-403 status contract. 185 tests pass, analyzer clean.

Open loop: this remains verified by unit tests only. The seek scenario must
be device-verified with the new logs before it is declared fixed.

### v1.2.2 build receipts (2026-12-02)

```
$ flutter analyze
No issues found! (8.8s)

$ flutter test
00:19 +185: All tests passed!

$ flutter build apk --debug --target-platform android-arm64
✓ Built app-debug.apk (46.9s)

$ flutter build apk --release --target-platform android-arm64
✓ Built app-release.apk (24.0MB, 165.2s)

$ tool/package_apk.sh debug arm64 && tool/package_apk.sh release arm64
dist/PaheBatcher-Mobile-v1.2.2-arm64-{debug,release}.apk
```

Release SHA-256: 37c652d55d964cdd7fc0b543f7b56ace1a594a8a6950bc4a589f22e567d9d78a
Debug SHA-256: 4d25d950d9602c722839016d62afe1d7f435fb936a2cac672ff4583c30ae8021

Both builds used a temporary 896m Gradle heap; the daemon was stopped and
gradle.properties restored to 1280m afterwards.

### 1:01 stop investigation and proactive refresh (2026-12-02, branch fix/pbm-1.2.3-token-refresh)

The user reported playback stops at ~1:01 (not only on seek). A three-subagent
TAM review found the ~60 s boundary is the CDN stream token lifetime, and that
v1.2.2's reactive recovery had code-verifiable bail-outs:

- the master/root playlist route was never rebound (`_freshUrisByPath` only
  recorded resources referenced inside playlists);
- a plain upstream `TimeoutException` skipped re-resolve entirely;
- the resolver was unbounded (two site WebView fetches, each up to 60 s x 5
  retries) and could stall the whole player wave;
- `_freshUrisByPath` aborted all recovery on one bad playlist fetch;
- only two retry attempts, and a path-rotated CDN left the old URL in place.

Fixes on this branch:

- **Proactive token refresh every 40 s** while a stream is active — tokens are
  renewed before the ~60 s expiry, so linear playback no longer reaches a
  dead token. Reactive recovery stays as the fallback.
- root route is now included in the fresh URI map; path-rotation fallback
  rebases onto the fresh master while keeping each file's own query;
- `TimeoutException` now triggers re-resolve; attempts raised to 3;
- the resolver is bounded to 15 s and bad fresh playlists are skipped so one
  failure cannot abort the whole recovery;
- diagnostic logs: decoded 403 body, status conversion, and whether a rebound
  actually changed the upstream (local filename only — never tokens/cookies).

New tests: stall recovery via re-resolve, master-route refresh, plus the
existing 403/per-file-token/Range suite (all fakes now rotate per-file tokens
on re-resolve, modelling the real CDN). 187 tests pass, analyzer clean.

Open loop: still unit-test-only. If the 1:01 stop persists, capture the
`HLS proxy ...` / `PaheHTTP ...` logs around the stop (see the device plan in
the v1.2.2 notes) — the new `rebound ... changed=` line settles whether a
fresh token was actually adopted.

### v1.2.3 build receipts (2026-12-02)

```
$ flutter analyze
No issues found! (10.8s)

$ flutter test
00:27 +187: All tests passed!

$ flutter build apk --debug --target-platform android-arm64
✓ Built app-debug.apk (73.6s)

$ flutter build apk --release --target-platform android-arm64
✓ Built app-release.apk (24.0MB, 144.6s)

$ tool/package_apk.sh debug arm64 && tool/package_apk.sh release arm64
dist/PaheBatcher-Mobile-v1.2.3-arm64-{debug,release}.apk
```

Release SHA-256: 057d72b505957b57c1f74f9508c3573b6c8dde95c51b1f76f141999903bd5335
Debug SHA-256: 244edd9c0c96ec1cb9c0ea1e24dee28f830e9c961f967aa150110f048a7eff71

Both builds used a temporary 896m Gradle heap; the daemon was stopped and
gradle.properties restored to 1280m afterwards.

## Open loops

- Device verification of the startup gate, poster expand, stream Stop/re-resolve,
  notification actions and watchlist check flows is still outstanding; this
  round was verified with analyzer/tests/build only.
- The proxy re-resolve rebinds routes by URL path. A CDN that changes media
  paths (not just query tokens) on re-resolve would need a fresh playlist URL
  handed to mpv; not observed on the test series.
- FR-10.4 monochrome notification icon: drawable added; the foreground-task
  plugin does not expose an icon option, so the small icon remains the plugin
  default for the persistent notification (the completion notification uses
  the new drawable).
- Release signing still falls back to debug keys without `key.properties`;
  production signing remains a human gate.
- SDK 35 vs plugin-requested 36 build warning persists (pre-existing, non-blocking).
- Gradle wrapper scripts were written locally (not generated by a Gradle
  distribution task). The green CI run on a clean runner discharges this:
  `./gradlew` bootstrapped Gradle 8.14 and built the APK successfully.
