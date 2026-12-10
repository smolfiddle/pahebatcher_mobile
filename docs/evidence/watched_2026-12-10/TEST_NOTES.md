# Stage-7 device test — watched markers + notification fix (2026-12-10)

Author: smolfiddle. Device: TECNO KL6 (Android, model KL6-OPPJ), USB via
adb (`ADB_VENDOR_KEYS=~/.android`; device initially `unauthorized` until
vendor keys were set). App: debug APK from commit `c0f86a4`
(sha256 `8e21f5cc…fa`), installed `-r` over the existing install
(first-installed 2026-11-04) so real download data was exercised.
Driver: bundled `uitap.py`; screenshots numbered in this folder.

## Results

| # | Flow | Result | Evidence |
|---|------|--------|----------|
| 1 | Cold launch ×3 with 9 completed downloads restored; completion notifications in shade | **PASS** — 0 `Download complete` posts every launch (old code posted 9) | `01-launch.png`, dumpsys counts |
| 2 | Downloads tab renders restored queue | PASS — `Queue idle 100% · 9 done` | `02-downloads.png` |
| 3 | Series page: Play + eye buttons on completed tiles | PASS — `Play`, `Mark watched` on every tile | `03-series-episodes.png` |
| 4 | Manual eye toggle (E15) | PASS — tile `Completed · Watched`, header `9 done · 1 watched`, eye flips to `Mark unwatched` | `04-marked-watched.png` |
| 5 | Persistence: force-stop + relaunch | PASS — E15 still Watched, count intact | `05-persisted-after-relaunch.png` |
| 6 | Play E16 → chooser → mpv plays → back | PASS — auto-marked Watched, header 2 watched (see note A) | `06-play-chooser.png`, `07-playing-in-mpv.png` |
| 7 | Search (type query, results render) | PASS | `08-search-results.png` |
| 8 | Detail load; cross-surface identity | PASS — `23 episodes · 2 watched` from Downloads-made marks (title-keyed, session-independent); E15/E16 rows `Watched · Completed` with downloaded check badge coexisting | `09-detail-episodes.png`, `11-detail-watched-rows.png` |
| 9 | Detail action-sheet `Mark watched` (E1) | PASS — row `Watched`, count 3 | `10-detail-action-sheet.png` |
| 10 | Order toggle newest/oldest | PASS — tooltip/state flips both ways | dump labels |
| 11 | Stream E2: resolve dialog (cancelable) → mpv foreground → back | PASS — `2 Episode 2 Watched`, count 4 (stream auto-mark works) | `12-stream-playing.png`, `13-after-stream-back.png` |
| 12 | Select-mode bulk toggle | PASS both directions (mark E2 → 4 watched; unmark → 3) | `14-bulk-marked.png` |
| 13 | Watchlist tab, Settings tab, Downloads refresh button | PASS — all render/respond, queue summary unchanged after refresh | `15-watchlist.png`, `16-settings.png` |
| 14 | Crash scan | PASS — no FATAL / unhandled Flutter exceptions in app pid logcat | logcat |

## Defect found (pre-existing, NOT introduced by this round)

**In-app stream banner Stop is ineffective; banner state can go stale.**
Evidence: after the E2 stream test the banner showed
`Streaming to mpv · SUB` with a Stop button. Five taps on it (label tap,
raw taps at two coordinate estimates) never tore anything down —
`StreamService` stayed foreground (`dumpsys activity services`).
The *notification* Stop action did work: `StreamService` gone within 6 s
(`18-notification-shade.png`, `19-stream-notif-expanded.png`) — but the
in-app banner still displayed the stream afterwards, until the app was
force-stopped (after which it correctly showed nothing).

Code anchors: `lib/presentation/widgets/active_stream_banner.dart:40`
(`ref.read(streamSessionProvider).stop()`), `lib/services/stream_session.dart`
(session lock + broadcast `_state`), `lib/services/hls_proxy.dart:175`
(`stop()`), `lib/presentation/providers/stream_providers.dart:86`
(notification stop calls `proxy.stop()` directly, bypassing the session).
Suspects for the Stage-8 fix round: session `_opLock` held by a
never-completing operation, or `activeStreamProvider` holding a stale
session instance (notification stop bypassing the session leaves banner
state behind — the two-instance/stale-subscription theory fits both
symptoms). No stream/banner files were changed in `c0f86a4`, so this is
not a regression from the watched/notification round. Workaround until
fixed: stop via the notification action, or force-stop the app.

## Notes & harness artifacts (not app defects)

- (A) Play auto-mark fires when the Android chooser *launches*
  (`openFile` returns ok on intent start), i.e. before a player is
  chosen. Cancelling the chooser still marks the episode. Reversible via
  the manual toggles; recorded as known semantics in spec FR-4.5
  ("started playing"). Flagged here for owner awareness.
- Keyboard-open tab misses: several nav taps landed on the soft keyboard
  (uitap taps at y=2340 while IME covered the nav bar). App behaved
  correctly throughout; retest with IME hidden passed.
- One early harness tap intended for the Watchlist tab hit a search
  card's bookmark button instead. Current device state: *The Exiled
  Heavy Knight…* **is in the watchlist** (filled bookmark, listed on the
  Watchlist tab). It may have been toggled ON by that tap — untoggle
  from the detail bookmark if unwanted.
- Test-created watched marks (E15 manual, E16 auto, E1 sheet, E2
  bulk/stream) were all removed during cleanup; final state verified
  back to baseline (`23 episodes`, `9 done`, 0 watched).
- No `Download complete` entries in shade at any point, including the
  expanded-shade check (`18-notification-shade.png`).
