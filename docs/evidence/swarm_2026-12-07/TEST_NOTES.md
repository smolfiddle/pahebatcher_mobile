# Stage 7 Target Test Notes — 2026-12-07 (TECNO KL6, Android 12)

Driver: bundled TAM `uitap.py` (selftest ok, 113 checks). Device:
13283374B9002890 (TECNO KL6). Build under test: release APK from
`c200974` + banner/stop fixes (rebuilt once mid-test, see defects).

| # | Flow | Result | Evidence |
|---|------|--------|----------|
| 1 | Launch → shell (4 tabs) | PASS | `01-shell-search.png`, dump-labels |
| 2 | System nav-bar color matches tab bar | PASS (pixel-identical (38,29,31) bottom edge vs tab bar, dark theme) | `01/03` screenshots + pixel sample |
| 3 | Startup Cloudflare gate | PASS (skipped by returning user; not re-triggered) | — |
| 4 | Search "death note" → result cards | PASS (bookmark buttons visible on cards, D3-07) | `04-search-results.png` |
| 5 | Open detail → episodes load | PASS | `05/06` (06 retaken correctly after harness BACK mistake) |
| 6 | Per-series SUB/DUB chips switch batch audio | PASS: tap DUB → `Download all (DUB)` present, chip checked | `06-detail-dub-selected.png` |
| 7 | Single-episode DUB download | PASS: E4 queued via dialog DUB; `E004 - DUB.mp4` 77 MB on device 11:51; E7 (`E007 - DUB.mp4` 82 MB 11:54) likewise. E1/E2 DUB files from user's own earlier testing also present (Dec 4) | `08-queued-dub.png`, `adb ls` listing in session log |
| 8 | Downloads tab state/grouping | PASS: `Death Note 2 downloads · 2 done`, summary card | `13-downloads-after-dubs.png` |
| 9 | Foreground downloads notification icon | PASS at resource level: active record `icon id=0x7f070062` = `drawable/ic_stat_download` on installed APK (aapt2). Initially OS-blocked (app notifications OFF, importance=NONE, 94 blocked); enabled in Settings during test — **left ON**, user may re-disable | `11/12-shade-*.png`, dumpsys |
| 10 | Stream E5 → mpv pinned launch | PASS: dialog showed Cancel (D3-01); resolve completed → mpv foreground, proxy serving segments (logcat) | `17-stream-resolving-cancel.png`, `19-mpv-playing.png` |
| 11 | Streaming without floating window | PASS: user resumed and watched fullscreen; proxy segments 141/142 served at 12:37:50 by background PaheBatcher (pid 30109) with StreamService foreground; screenshot shows Death Note playing | `30-user-streaming-now.png` |
| 12 | Settings About version | PASS: `PaheBatcher 1.2.4` | `21-settings-about.png` |
| 13 | Watchlist tab | PASS (tab renders; entries from prior use) | `14-watchlist-tab.png` (mid-rotation capture, retaken implicitly by tab dumps) |

## Defects found (Stage 7) → Stage 8 fixes

1. **Stream banner rendered under the status bar** (`SafeArea(top: false)`):
   text collided with clock/battery icons and the Stop button sat in the
   system-bar tap zone (`01-shell-search.png`). FIXED: SafeArea top honored.
   Re-verified on device: banner sits below status bar, Stop fully visible
   (`25/27-banner-fixed-*.png`).
2. **Stop teardown wedge**: banner Stop taps cleared the UI eventually but
   `HttpServer.close(force:)` never completed against mpv keep-alive
   connections — proxy kept serving (segment 142 at 12:37 in the same
   session) and `StreamService` stayed foreground (leaked FGS + wakelock).
   FIXED in code: fire-and-forget close, bounded+retrying keep-alive stop,
   guaranteed `_clearState` in session stop. Analyze clean, tests green.
   **On-device re-verification of the full stop path (banner clears AND
   service dies) is PENDING** — deferred so as not to kill the user's
   in-progress stream with a reinstall; verify on next install.
3. Harness artifacts (not app defects): BACK key popping detail→search;
   recent-search chip tap injecting a garbled query (`22-search-retry.png`);
   landscape rotation from mpv confusing coordinate taps; uiautomator
   dumps during rotation showing stale bounds.

## Device state changes made during testing (disclose)

- Enabled "Allow notifications" for PaheBatcher in Settings (was OFF) to
  verify the notification icon visually — **left ON**.
- Rotation locked to portrait temporarily, then restored
  (`accelerometer_rotation=1`, `user_rotation` deleted; verified).
- Force-stopped the app once to clear a stale stream banner from the
  user's earlier testing.
- Downloads created on device during tests: E004/E007 DUB (from the
  tester) in `Download/PaheBatcher/Death Note/`.

## Open loops from Stage 7

- Stop-path full verification (banner + StreamService death) on the
  rebuilt APK — next install.
- Light-theme nav-bar pixel check (dark verified; theme follows system,
  device was in dark mode).
- Non-mpv fallback (chooser when mpv absent) cannot be exercised on this
  device (mpv installed and preferred by design) — code path verified by
  unit tests only.
- Long-episode memory behavior (C1-06 remainder) not measured here.
