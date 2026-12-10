# Evidence — watched markers + download-complete notification fix (2026-12-10)

Author: smolfiddle. Method: main-context codebase read, then 4 parallel
read-only TAM subagents (downloads correctness, network/streaming,
state/persistence, design/UX). Findings verified in main context before
any fix (gate law); deferred findings recorded below, not silently fixed.

## User reports addressed

1. **"Download Complete" lingers / re-pops on every app launch.**
   Root cause (verified): `download_providers.dart` subscribed to
   `watchTasks()` *before* `await repository.restore()`. `watchTasks()`
   synchronously emits the still-empty in-memory map, which burned the
   C1-04 seeding flag; restore()'s emission then looked like live
   transitions, so **every historical completion re-notified on every
   launch**. Native side compounded it: a fresh timestamp notification ID
   per post, no timeout, no content intent (`MainActivity.kt:137`).
   Fix: restore first, seed completed IDs from restored state, subscribe
   after (`newlyCompleted()` helper, unit-tested); native completion now
   uses one stable ID (88001, re-posts replace), 30 s `setTimeoutAfter`,
   a content intent opening the app, and a v2 LOW-importance channel
   (no heads-up over the foreground app). Spec §6.10 amendment 2026-12-10.
   Note: shade entries posted by older builds used per-post timestamp IDs
   and have no timeout — swipe them once; nothing new is posted for
   already-downloaded episodes.

2. **Watched/viewed markers in all episode lists.**
   New persisted store (`WatchedRepository`, SharedPreferences, serialized
   writes mirroring `RecentSearchRepository`): key = normalized title +
   episode number (audio/session independent, survives session rotation).
   Shown as a `Watched` subtitle + dimmed title in the anime-detail episode
   list and the downloads series page, with `X watched` counts in both
   headers. Manual toggle: detail episode action sheet, downloads-series
   eye button, select-mode bulk toggle. Auto-mark (quietly, reversible via
   the same toggles) when a downloaded episode or a stream successfully
   opens in the external player; a failed open marks nothing. Semantics:
   "started playing" — the external player exposes no finish signal.
   Watched state never feeds watchlist-check planning. Spec §6.4 FR-4.5
   amendment 2026-12-10.

## Other obvious QoL in this round

- Downloads series tile: visible Play button for completed episodes
  (tap-to-play was undiscoverable; Delete kept beside it).
- Downloads tab nav badge with failed count (visible from every tab).
- Downloads summary headline no longer prints a literal "0 paused".
- Watchlist empty-state copy corrected (bookmark button, not long-press).
- `resetHistory` also clears pending episode numbers (state-swarm F3):
  surviving pending intent previously resurrected reset history.

## Receipts

- `flutter analyze` — `No issues found!` (verbatim, run after edits and
  after test additions).
- `flutter test` (full) — `223 passed` (`All tests passed!`), including
  new `watched_repository_test`, `watched_providers_test`, the
  `newlyCompleted` seeding regression test, and the strengthened
  `resetHistory` test.
- APK: `flutter build apk --debug --no-pub` (single sequential run,
  `JAVA_HOME=~/java/jdk-17.0.19+10`, existing caps untouched:
  `org.gradle.workers.max=1`, `-Xmx1280m`) —
  `build/app/outputs/flutter-apk/app-debug.apk`, 159M,
  sha256 `8e21f5cc450a116c18d9b58046d09d3af317effdbd527298c6c0461bfc4d48fa`.
  Gradle daemon stopped after the compile (`./gradlew --stop`, verified
  0 Gradle daemons); intermediate Kotlin-only compiles were likewise
  followed by `--stop`. One genuine compile error was caught and fixed
  (`NotificationCompat.Builder.setTag` unresolved in this AndroidX
  version — removed; the stable-ID slot needs no tag). Host note: system
  Java 21 is JRE-only (no `javac`); JDK 17 at `~/java` is the build JDK.

## Deferred swarm findings (recorded, not in this round's scope)

Network axis (no classic hangs remain on swarm-fixed paths): NET-01 manual
`cf_clearance` never injected into the WebView jar (High, needs transport
work + tests); NET-03 unbounded `loadUrl()`/`run()` awaits; NET-06 clearance
resurrection races; NET-04 uncancellable stream resolver. State axis:
F1 relink-orphaned history writes, F2 title-only planner matching, F4 config
save serialization, F5 malformed `check` object quarantine. Design axis:
next-unwatched jump chip (needs scroll controller), search/watchlist
watched counts. Each needs its own fix round with tests; none block this
round's user-visible changes.

## Open loops

- Stage 7 device pass DONE 2026-12-10 on TECNO KL6 (same day, follow-up):
  `docs/evidence/watched_2026-12-10/TEST_NOTES.md` — all new features
  verified on-device (0 completion posts across 3 cold launches with 9
  restored completions; watched manual/auto/bulk/cross-surface flows;
  search/detail/watchlist/settings/refresh regression pass; no crashes).
  One pre-existing defect reproduced and recorded there: the in-app
  stream banner Stop button is ineffective and banner state can go
  stale (notification Stop works; no stream files changed in this
  round). Stage-8 fix pending for that finding.
- Debug APK only; release is a human-gated Stage 9 with signing.
- Committed locally only; not pushed (push is a human gate).
