# Phase-1 debloat — verification (2026-12-10)

Author: smolfiddle. Scope (owner-approved): safe deletes only.
4 read-only subagents (dead code/deps, duplication, UX bloat, latent
wrongs); findings verified in main context (grep counts). Wrong-fixes
and consolidations deferred to later rounds by owner choice.

## Removed

- Deps with 0 imports: `cupertino_icons`, `uuid`, `flutter_native_splash`
  (splash is committed `android/res` resources; launch verified on device).
- Dead members: `SegmentStore.removeSegment`, `HlsFetchException.isClientError`,
  `WatchlistCheckService.isRunning`, `AnimeDetail.episodeNumbers`,
  `WatchlistCheckSettings.fromConfig`, `episodeDownloadKey` (+ tautology
  test), `StreamSession.localUri` getter (+ now-unused `_localUri` field),
  dead re-export shim in `pahe_http_client.dart`.
- Assets: `pahebatcher.svg` deleted (never referenced);
  `assets/branding/` unbundled (843 KB generation inputs kept in repo,
  no longer shipped in APK — verified via APK listing).
- UI: Settings Storage/Diagnostics sections (dead Download-location tile,
  Config-snapshot copy with no restore path), search-card long-press
  watchlist toggle (visible bookmark remains), duplicated recent-search
  empty-state chrome, Downloads pull-to-refresh (AppBar refresh remains).

## Receipts

- `flutter analyze` → No issues found (after removing a now-unused
  `_localUri` field the compiler flagged).
- `flutter test` → 222/222 (one intentional update: watchlist_flow test
  now uses the bookmark button instead of the removed long-press).
- APK single sequential debug build, Gradle stopped after (0 daemons):
  sha256 `77db8326c86f73469b593281530d8747f733a1bfcf0cf5db76a5d8549b3041f4`.
  Note: debug APK total size is dominated by per-ABI native libs +
  snapshots (185M this build vs 159M earlier — build variance in debug
  artifacts); the debloat delta is the ~0.9 MB assets + 3 lockfile deps.
- Device (TECNO KL6): launch/home OK without splash plugin,
  Settings sections gone (`02-settings.png`), recent-search chrome
  deduplicated, Downloads refresh icon works, 9 completions intact.

## Deferred (recorded in swarm reports, not this round)

Wrong-fixes: keep-alive start() PlatformException swallow, notification
Stop=Pause mislabel, TaskRegistry unknown-shape quarantine, onboarding
_finish catch + gate persistence, manual-clear false confirm, Settings
dropdown trap, About hard-coded version, dead single-audio Chip,
misleading counts, pre-Q pendingSaveResult hang, spec drift.
Consolidations (~280–320 lines): snackbar-helper bypasses (31 sites),
enqueue counting duplicate, `_checkAll`≡`_checkOne`, `_backupCorrupt`×3,
queue menus, tile chrome. Phantom watchlist-check fields: owner decision
pending (port spec documents persisted-but-inherited as deliberate V1).
