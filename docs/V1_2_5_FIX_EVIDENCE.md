# PaheBatcher Mobile v1.2.5 — Release Evidence

Release of the 2026-12-07 rounds, following the previous release standard
(bump commit → annotated tag → GitHub release with debug+release APKs and
SHA-256 sidecars).

## What shipped in 1.2.5

- **User-feedback fixes** (`docs/FEEDBACK_FIX_EVIDENCE_2026-12-07.md`):
  Android 12 black navigation-bar strip, foreground notification icon
  (was a white square), per-series SUB/DUB selector + honest resolver
  failure + watchlist AppConfig audio inheritance (DUB-requested-SUB
  reports), stream player chooser fallback when mpv is absent, release
  asset naming/README guidance.
- **Swarm audit fix round** (`docs/SWARM_FIX_EVIDENCE_2026-12-07.md`):
  all 79 findings from the 4-agent TAM audit across downloads, network/
  streaming, state, UX, and build/spec.
- **Stage-7 device findings** (`docs/evidence/swarm_2026-12-07/TEST_NOTES.md`):
  stream banner status-bar inset; stream-stop teardown un-wedged
  (fire-and-forget server close, bounded service stop).

## Verification (this machine, release candidate)

- `flutter analyze` → No issues found!
- `flutter test` → 217 passed
- `flutter build apk --debug --target-platform android-arm64` → built
- `flutter build apk --release --target-platform android-arm64` → built
  (24.1 MB); Gradle daemon stopped after compilation
- `tool/package_apk.sh debug arm64` + `release arm64` → dist artifacts
- `sha256sum -c` on both sidecars → OK
- On-device acceptance (TECNO KL6, Android 12) via the TAM uitap driver:
  nav-bar pixel check, DUB chip flow, single-episode DUB downloads
  (E004/E007 files on device), notification icon resource verified in
  dumpsys/aapt2, mpv streaming fullscreen without the floating window
  (proxy segments served by the background process), stream banner +
  cancel dialog, Settings About 1.2.5.

## Artifacts

- `PaheBatcher-Mobile-v1.2.5-arm64.apk` (23 MB) — install this one
  SHA-256: `4c45940a2541a966ebcbf847b5dea36533601d77db638af2277b5d983409140e`
- `PaheBatcher-Mobile-v1.2.5-arm64-debug.apk` (92 MB) — developer evidence
  SHA-256: `1cfb067656df594e1d6da2a56e06f0e5211c5abe4c41e2aa59ecee084a15dbd7`

## Known limitations (carried, honest)

- Release APK uses the existing debug signing config (no local
  key.properties); the build now warns loudly about it. Production signing
  remains a human gate.
- Full stop-path re-verification (banner clears AND native service dies)
  needs one more on-device stream cycle on this build; the wipe-out fix is
  code-verified + unit-tested, and streaming itself was device-verified.
- In-app remuxer remains bytes-in-memory inside its isolate (C1-06
  remainder); god-file split deferred (ARCH-04).
- See README "Known limitations" and the two evidence docs above.
