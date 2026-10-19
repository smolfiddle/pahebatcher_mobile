# Phase 1 Evidence

Date: 2026-10-19
Spec: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0)
Stage: P1 foundation. Exit criteria: app runs, logo/splash correct, settings
persist.

## What was built

- App shell with four-tab bottom navigation (Search, Downloads, Watchlist,
  Settings), theme seeded from brand pink `#F52973`.
- Three-step onboarding with legal disclaimer, shown once and persisted
  (FR-1.1).
- Versioned config (`config.json`, schema 1) with defaults per spec section
  8.7, validation with fallback and substitution logging (FR-1.2, FR-1.3,
  FR-1.5), atomic writes.
- Settings screen editing quality, audio variant, parallel episodes, segment
  workers, resolve-ahead, keep-temp, auto-retry, cache TTL, clearance TTL.
- Branding: adaptive launcher icon, Android 12+ splash, in-app SVG logo.
- P0 clearance PoC kept reachable from Settings in debug builds only.

Deviations from spec during P1: none in requirements. `version` in
`pubspec.yaml` is still the scaffold default `1.0.0+1`; versioning is deferred
to the release stage.

## Command receipts

`flutter analyze`:

```
Analyzing flutter_pahebatcher...
No issues found! (ran in 7.7s)
```

`flutter test`: 21 tests, all passed. Full log at
`docs/evidence/p1/test.txt`. Suites: app config, config repository, app shell
widget flows, atomic segment store spike, challenge detection.

Debug APK: `build/app/outputs/flutter-apk/app-debug.apk`
SHA-256 in `docs/evidence/p1/checksums.txt`.

## Device run (emulator)

Environment: `Medium_Phone_API_36.1`, x86_64, Android 16. Debug APK installed
after uninstall of the P0 build, so first launch was a clean state.

Flow evidence:

| File | Shows |
| :--- | :--- |
| `p1-01-onboarding.png` | Onboarding step 1, logo, Next button |
| `p1-02-onboarding-disclaimer.png` | Onboarding step 3, disclaimer |
| `p1-03-shell-search.png` | Shell with four tabs after finishing onboarding |
| `p1-04-settings-default.png` | Settings with spec defaults (1080p, 2, 8, 3) |
| `p1-05-settings-changed.png` | Quality switched to 720p, keep-temp enabled |
| `p1-06-settings-persisted.png` | Same values after force-stop and relaunch |
| `p1-07-tab-downloads.png` | Downloads tab empty state |
| `p1-08-tab-watchlist.png` | Watchlist tab empty state |
| `p1-09-splash.png` | Android 12 splash with centered logo |
| `p1-10-launcher-icon.png` | Launcher icon in the app drawer (cropped) |

Persistence proof, raw file read from the device after the cold relaunch:

```
$ adb shell run-as com.pahebatcher.pahebatcher cat app_flutter/config.json
{
  "schemaVersion": 1,
  "quality": "720p",
  "audio": "sub",
  "maxParallel": 2,
  "hlsWorkers": 8,
  "outputDir": "",
  "keepTemp": true,
  "resolveAhead": 3,
  "cacheTtlMinutes": 15,
  "autoRetry": true,
  "clearanceTtlHours": 24,
  "manualCookie": null,
  "manualUserAgent": null,
  "onboardingSeen": true
}
```

Accessibility spot check through `uiautomator`: tabs expose
`Search&#10;Tab 1 of 4` style content descriptions, tiles expose their labels
and switch state (`checked="true"`), so NFR-6.1 holds for P1 surfaces.

## Exit criteria

| Criterion | Status | Basis |
| :--- | :--- | :--- |
| App runs | Met | Installed and driven on emulator, screenshots above |
| Logo/splash correct | Met | Splash and adaptive launcher icon captured |
| Settings persist | Met | Config file read back after force-stop |

Open loops:

- Physical API 34 arm64 device still not tested (carried from P0).
- Onboarding text is English only; localization is deferred (NFR-6.3).
- No dark-theme screenshot evidence yet; theme follows system.
- Launcher icon rendering depends on the system's themed-icon treatment; the
  flat `#FCF9F9` background appears tinted by the launcher on this emulator.
