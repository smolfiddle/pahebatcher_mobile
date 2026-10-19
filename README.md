# PaheBatcher Mobile

Flutter Android port of the `pahebatcher` CLI. The authoritative contract is
[`spec_flutter_pahebatcher.md`](spec_flutter_pahebatcher.md); read it before
changing code.

## Status

Phase 2 complete on the API 36.1 emulator, awaiting acceptance. No download or
playback features yet.

- P0/R1: `lm_video_download` audit. The package does not expose per-segment
  hooks and does not perform atomic segment writes. An app-owned segment store
  spike now covers the spec guarantees.
- P0/R2: Cloudflare WebView clearance proven on the API 36.1 emulator. Challenge
  solved, `cf_clearance` captured, and cold relaunch stayed cleared.
- P1: app shell with four-tab navigation, onboarding, versioned config with
  validation, settings persistence, adaptive launcher icon and splash.
- P2: search and episode listing on device, Kwik outer extraction, retry
  policy, challenge recovery. Spec 8.1 carries an approved amendment: site
  requests run through a hidden WebView `fetch()` transport because Cloudflare
  rejects Dart's TLS fingerprint even with a valid clearance cookie.

Evidence and decisions live in [`docs/P0_EVIDENCE.md`](docs/P0_EVIDENCE.md),
[`docs/P1_EVIDENCE.md`](docs/P1_EVIDENCE.md) and
[`docs/P2_EVIDENCE.md`](docs/P2_EVIDENCE.md).

## Requirements

- Flutter 3.24 or newer, Dart 3.5 or newer
- Android SDK with compileSdk 35
- Android device or emulator (API 24+)

## Commands

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
flutter run -d <device-id>
```

## Open loops

- WebView clearance has not been proven on a physical arm64 API 34 device; only
  the API 36.1 x86_64 emulator was used.
- Kwik in-page extraction (`resolveStream`) is implemented but not verified
  end-to-end on device; no P2 UI path reaches it.
- Poster thumbnails show placeholders on the emulator; the image pipeline still
  uses the blocked Dio path.
- Manual-entry clearance and expiry handling are unit-tested only.
- The HLS engine wrapper, foreground service, playback, and export paths are
  not implemented.
