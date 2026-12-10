# PaheBatcher Mobile, Agent Rules (The Artifact Method)

The specification file `spec_flutter_pahebatcher.md` is the source of truth.
Read it before any implementation work. If reality contradicts it, stop and
ask; spec amendments are deliberate and attributed, never silent.

The 2026-12-10 round (author: smolfiddle) fixed the "Download complete"
notification re-firing on every launch (restore-before-seed ordering in
`download_providers.dart`; stable-ID, 30 s-timeout, tap-to-open native
notification), added persisted watched-episode markers across both episode
lists (auto-mark on successful play/stream open, manual + bulk toggles;
spec 6.4 FR-4.5 / 6.10 amendments), a visible Play button and failed-count
nav badge, and the `resetHistory` pending-clear fix. Evidence:
`docs/WATCHED_NOTIFICATION_EVIDENCE_2026-12-10.md` (analyze clean, 223 tests
green, debug APK built with Gradle killed after compile). Stage-7 device
pass done 2026-12-10 on TECNO KL6 (`docs/evidence/watched_2026-12-10/TEST_NOTES.md`):
all new features verified on-device, no crashes; one pre-existing defect
reproduced — stream banner Stop ineffective / stale banner state
(notification Stop works), Stage-8 fix pending. Later same day the owner
revised watched to indicator-only (row tint set by play/stream, no manual
toggles — AniList owns tracking; spec FR-4.5 superseding amendment),
verified on-device (`docs/evidence/indicator_2026-12-10/TEST_NOTES.md`).
Network/state swarm
remainders are recorded in the evidence doc. Released 2026-12-10 as
v1.2.6 (bump commit 1bcf9db, gh account/identity smolfiddle): standard
4-asset manual packaging (arm64 release + debug APKs with .sha256
sidecars, Android Debug cert matching v1.2.5), CI run 48531495075 green,
checksums re-verified by re-download. The release APK itself was not
re-installed on hardware (phone disconnected); the identical-code debug
build was device-verified above.

Current stage: P3.6 (download reliability) + P5 (watchlist relinking,
downloads UX) + P6 hardening (audit fixes) + P6.5 optimization round
(2026-10-31, `docs/P6_5_EVIDENCE.md`) implemented. P5 reconciliation is
DESCOPED (2026-10-31, spec 6.8 amendment): watchlist stays manual +
relinking. P6.5 fixed 26 of 27 swarm findings (`docs/OPTIMIZATION_SWARM_2026-10-31.md`);
the §5.1 component split (ARCH-04) is deferred with reason. The 2026-11-03
fix round addresses the v1.1.0 shared-WebView hang (downloads/streams stalled
at the buffer boundary and retry hung), the 19-second external-player stall
(proxy backpressure + WebView media drain), the batch SUB/DUB default, and adds
persisted queue pause/resume/retry-failed plus the downloads UX pass. Evidence:
`docs/V1_1_1_FIX_EVIDENCE.md`. In-app `media_kit` playback is descoped
permanently (2026-10-21): external player is the product decision. Phase 3 is
developer-verified and accepted; T-10 waived. Evidence: `docs/P0_EVIDENCE.md`
through `docs/P6_5_EVIDENCE.md`. Spec 6.5, 8.2, 8.4, 9.2 and 11.2 carry the
2026-11-03 amendments; 8.4 also carries the external-player and P4-descoping
amendments.

The 2026-11-11 v1.1.2 fix round is on branch `fix/pbm-1.1.2-downloads-ux`:
stable library dedupe across AnimePahe session rotation, owner-safe MediaStore
publishing (no overwrite), page-level auto-retry, visible Download all/Range
buttons with the old three-dot batch menu removed, recent searches, search
loading/error polish and a structured README with fresh screenshots. Evidence:
`docs/V1_1_2_FIX_EVIDENCE.md`. Released 2026-11-11 as v1.1.2 (tag c4d2f1f)
after the user explicitly requested the release. Spec 6.5, 9.2 and 11.2 carry
the 2026-11-11 amendments.

The 2026-12-01 v1.2.0 round (branch `fix/pbm-1.2.0-hardening-features`,
released as tag `v1.2.0`) added: owner-safe deletes for borrowed MediaStore
output, loopback-proxy re-resolve on CDN token expiry (the ~60 s stream stop),
a cancellable active stream with a Stop banner, a dismissible startup
Cloudflare gate, local `poster.jpg` preference with full-screen expand,
notification controls, and the foreground `watchlist check` V1 port with a
v2 watchlist envelope. The 2026-10-31 FR-8.2/8.3 descope was reversed with a
dated main-spec amendment; `docs/specs/watchlist_check_port.md` is approved.
Evidence: `docs/V1_2_0_FIX_EVIDENCE.md`. Post-release CI fixes pin Flutter
3.41.7 and restore Gradle 8.14 / AGP 8.11.1 / Kotlin 2.2.20: newer Flutter
forces AGP 9, which `flutter_inappwebview_android` 1.1.3 rejects. CI is green
on `main` (run 46469974408).

The 2026-12-07 user-feedback fix round (from the Reddit release thread)
fixed: the black Android navigation-bar strip on Android 12 (system bar now
matches the in-app NavigationBar color, contrast enforcement off); the
downloads foreground notification showing the launcher icon as a white
square (now the monochrome `ic_stat_download` small icon via manifest
meta-data + `NotificationIcon`, per spec 9.3); DUB requested but SUB
downloaded (per-series SUB/DUB selector on the detail screen, honest
failure on unlabeled multi-link play pages, watchlist check now inherits
AppConfig audio instead of always queueing SUB); streaming on devices
without mpv (mpv pinned intent first, Android chooser fallback only when
mpv is absent — spec 8.4 amendment); and release-asset confusion (release
APKs drop the `-release` suffix from the next packaging, README now states
which file to install). Also fixed the stale Settings About version
(1.1.2 → 1.2.4). Evidence: `docs/FEEDBACK_FIX_EVIDENCE_2026-12-07.md`.
Device verification on Android 12 hardware is still open.

The 2026-12-07 swarm fix round then addressed all 79 findings from the
4-agent TAM audit (two correctness, one design, one architecture swarms):
downloads (enqueue serialization, library-identity dedupe, edition filenames,
file-based isolate remux, persisted auto-retry deadlines, MediaStore
validation, orphan sweeps), network/streaming (proxy generation guards and
overall refresh deadline, WebView reset/queue flushing, prompt cancellation,
key-URI re-resolve, challenge false positives), state (serialized watchlist
mutations, legacy-only title matching, pending-history persistence, removal
of the plaintext manual-cookie config fields, corrupt-file quarantine),
UX (cancelable stream dialog, stale-while-revalidate search, batch/range
busy+validation, shared confirm/busy dialogs, provider error views), and
build/spec (SHA-pinned CI actions, release compile check, loud debug-signing
warning, spec drift corrections, revision 1.3). Known remainders, recorded
in the evidence doc: the in-isolate remuxer is still bytes-in-memory inside
the isolate, the §5.1 god-file split stays deferred (ARCH-04), and device
verification is still open. Evidence:
`docs/SWARM_FIX_EVIDENCE_2026-12-07.md` (217 tests green, analyze clean,
debug+release APKs build). A Stage-7 device pass (TECNO KL6, TAM uitap
driver; `docs/evidence/swarm_2026-12-07/TEST_NOTES.md`) then fixed the
stream-banner status-bar overlap and the stop-teardown wedge. Released
2026-12-08 as v1.2.5 (tag `v1.2.5`); evidence:
`docs/V1_2_5_FIX_EVIDENCE.md`.

## Non-negotiables

- **Analyzer loop.** Run `flutter analyze` after every few files. Zero issues
  before continuing. Report analyzer output verbatim, never summarized away.
- **Tests before push.** Run `flutter test` fully green before any push. Never
  push a red tree.
- **Never push without being asked.** Commit locally at stage completion;
  pushing, tagging, and releasing are human gates.
- **Never commit secrets.** No signing material, keys, tokens, or
  `key.properties`-style files. Verify with a secret/ignore audit before push.
- **Fix, don't feature-add.** During defect rounds, change only what the defect
  requires. Scope changes go back to the spec and the human.
- **Claims need receipts.** Every "done" or "fixed" carries evidence: command
  output, test results, screenshots, checksums.

## Commands

- Analyze: `flutter analyze`
- Test: `flutter test`
- Build: `flutter build apk --debug`
- Run on device: `flutter run -d <device-id>`
- Format: `dart format .`

## Workflow expectations

- Follow the stage order: correctness before design, design before deploy,
  deploy before device test, device test before release.
- Topology: parallel read-only subagents for audits; single context for
  sequential, stateful, or irreversible work (deployments, releases, secrets).
- Keep prompts as pointers. Context belongs in files: this spec, this AGENTS.md,
  committed docs, not in chat.
- Prefer small, honest commits with conventional messages.

## Device/UI work

- Prefer black-box verification on an emulator/device when the change is
  user-visible.
- Capture evidence: screenshots for each flow, raw outputs the app produced.
- Distinguish harness artifacts (driver bugs, accessibility quirks) from app
  defects before "fixing" anything.
- Never log `cf_clearance` values or other credentials. Record presence and
  cookie names only.

## Permissions

- Allow: build, test, analyze, format, read-only inspection.
- Ask: network access, installing tools, anything destructive to user files.
- Deny: writing outside the project, touching credentials or signing material.

## Open loops

Maintain a short honest list in the README or release notes: what was not
tested, not metered, or not secured yet. Do not silently drop known gaps.
