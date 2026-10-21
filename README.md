# PaheBatcher Mobile

Flutter Android port of the `pahebatcher` CLI. The authoritative contract is
[`spec_flutter_pahebatcher.md`](spec_flutter_pahebatcher.md); read it before
changing code.

## Status

Phase 3.6 (download reliability) + P5 (watchlist relinking, downloads UX) +
P6 hardening (audit fixes) implemented and device-tested on a physical TECNO
KL6 (Android 14, arm64). P3 is developer-verified and accepted for this build:
T-10 (foreground-service survival soak) is waived, and the separate human
acceptance gate is amended to the developer's device runs and evidence docs.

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
- P3: HLS engine with atomic segment store and resume, foreground keep-alive
  service, downloads UI (pause/resume/retry/cancel/delete, batch select and
  batch delete), per-episode SUB/DUB choice, the Android chooser for completed
  downloads, and mpv for HLS streams. Streaming uses a tokenized loopback HLS
  proxy so the player does not need the AnimePahe/Kwik Referer or UA, plus a
  `mediaPlayback` foreground service so Android does not freeze the proxy while
  the player is foregrounded. Completed files are published to
  `Download/PaheBatcher/<series>/` through MediaStore,
  with `poster.jpg` beside the episodes; a custom `outputDir` keeps the
  app-private path. Spec 8.2, 8.5
  and 8.6 carry approved transport, destination and referer amendments; 8.4
  carries the external-player, external-stream and mpv-only amendments.
- P3.5 (developer-added after app testing): manual watchlist add/remove with
  file persistence, and Downloads grouped by series.
- P3.6 (download reliability): scheduler with `RunToken` generation fencing,
  coalesced refill after every transition, content-key dedupe with
  `EnqueueOutcome`, serialized persistence (registry writer queue, manifest
  chain), playlist fingerprint with reset-on-drift, single retry owner,
  403 scope fix, WebView reset cascade fix, assembly memory reduction.
- P5: session ID relinking (search by title, normalized match), deleted-file
  detector (`validateOutputs`), series delete with confirmation, local-only
  series page from download tasks (no API fetch), `DownloadSeriesScreen` with
  episode actions. Export descoped (redundant — files in Download folder).
- P6 hardening: 30+ audit findings fixed (critical/high/medium/low). Watchlist
  matches by sessionId, dialog leak fixes, `.owner` sidecar, `toFilePath`
  guards, batch pagination, config snapshot fix, `watchTask` firstWhere race,
  fingerprint host, notification debounce, shared helpers.

Evidence and decisions live in [`docs/P0_EVIDENCE.md`](docs/P0_EVIDENCE.md),
[`docs/P1_EVIDENCE.md`](docs/P1_EVIDENCE.md),
[`docs/P2_EVIDENCE.md`](docs/P2_EVIDENCE.md),
[`docs/P3_EVIDENCE.md`](docs/P3_EVIDENCE.md),
[`docs/P3_5_EVIDENCE.md`](docs/P3_5_EVIDENCE.md) and
[`docs/DOWNLOAD_RELIABILITY_EVIDENCE.md`](docs/DOWNLOAD_RELIABILITY_EVIDENCE.md).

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

- T-10 was waived on 2026-10-21: foreground-service survival across 30 minutes
  of backgrounding was not recorded as a soak. The service record was observed
  during shorter runs, and the residual OEM background-kill risk is accepted.
- Only "Saga of Tanya the Evil" and "Isekai Izakaya" have been exercised
  end-to-end; other series and dual-audio pages are unverified on device.
- Downloads tiles can briefly show the poster placeholder while the poster
  loads, or keep it for tasks persisted before `posterUrl` existed.
- **In-app `media_kit` playback is descoped permanently (2026-10-21).**
  External playback is the product decision: mpv for HLS streams and the
  Android app chooser for downloaded MP4s. Users pick their preferred player.
  mpv is the only supported stream player; VLC and NextPlayer stall or crash
  on the proxy stream. Android 14+ and OEM background limits can still kill
  the app activity that hosts the proxy; the `mediaPlayback` foreground
  service reduces, but does not remove, that risk.
- Manual-entry clearance and expiry handling are unit-tested only.
- Android 15+ `dataSync` has a 6-hour/24-hour cap; downloads resume when the app
  is foregrounded (spec 8.3).
- Audit deferred items: `episodeDownloadKey` duplicates `dedupeKey`,
  `_onePerEpisode` audio availability check, P3.6 invariant test gaps,
  `segment_store_spike_test` tests spike not production code. Details in
  `docs/DOWNLOAD_RELIABILITY_EVIDENCE.md`.
