# Indicator-only watched revision — device verification (2026-12-10)

Author: smolfiddle. Device: TECNO KL6. APK sha256
`1ea5a9786c8242683d95f341d1634f5946d0a4c514caee8776dea8f2ba4d7d1f`
(debug, built single sequential run, Gradle killed after compile —
0 daemons verified). Owner revision: no eye/manual toggles anywhere;
watched is a row-tint indicator set only by playing a downloaded
episode or streaming. AniList remains the tracking surface.

| Check | Result | Evidence |
|-------|--------|----------|
| Downloads series: no eye buttons (`Mark watched` count 0), Play+Delete only | PASS | `01-no-eye-buttons.png` |
| Play E15 → chooser → mpv → back triggers tint | PASS — row primary-container tint, inverted pink badge, `Completed · Watched`, header `1 watched` | `02-row-tinted-after-play.png` |
| Detail list carries same tint cross-surface | PASS — `23 episodes · 1 watched`, E15 row tinted + `Watched · Completed`, downloaded check badge coexists | `03-detail-row-tinted.png` |
| Detail action sheet has no watched toggle | PASS — sheet is Play downloaded + Stream only | `04-sheet-no-toggle.png` |

Note: E15's mark on this device came from the test play above and is
now permanent by design (no manual untoggle; AniList owns tracking).
Unit receipts: `flutter analyze` clean; `flutter test` 223/223 on
re-run (first run had one unidentified flaky failure, not reproduced).
