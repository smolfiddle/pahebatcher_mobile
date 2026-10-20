# PaheBatcher Mobile, Agent Rules (The Artifact Method)

The specification file `spec_flutter_pahebatcher.md` is the source of truth.
Read it before any implementation work. If reality contradicts it, stop and
ask; spec amendments are deliberate and attributed, never silent.

Current stage: Phase 3.5 implemented and device-tested on a physical TECNO KL6
(Android 14). P3.5 was added by the developer after app testing: manual
watchlist add/remove and Downloads grouped by series. Phase 3 acceptance is
still pending and T-10 (30-minute foreground-service soak) is not met yet.
Evidence: `docs/P0_EVIDENCE.md` through `docs/P3_5_EVIDENCE.md`. Do not start
Phase 4 (playback) feature work beyond the approved external-player chooser
until P3 is accepted. P3.5 does not include P5 watchlist reconciliation. Spec
8.2 and 8.6 carry approved transport/referer amendments; 8.4 carries the
external-player amendment (all dated 2026-10-20).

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
