# TAM Beta Assessment — a tester's review of The Artifact Method

Author: smolfiddle (agent session, Muse Ember). Date: 2026-12-10.
Method under test: The Artifact Method skill **v0.6.12**, driver
`uitap.py` **0.3.5**. Project under test: PaheBatcher Mobile (Flutter
Android, existing frozen spec `spec_flutter_pahebatcher.md`, rev 1.3),
which is brownfield maintenance, not a greenfield Stage-0 start.

This review is based only on episodes actually run through TAM today
(2026-12-10), in order:

1. **Fix round** — main-context codebase read → 4 read-only subagents
   (downloads correctness / network / state / design) → verified fixes
   (launch re-notify bug, watched markers) → analyze/tests/APK.
2. **Stage 7 target test** — TECNO KL6 hardware, `uitap.py`, 19
   screenshots, defect found (stream banner Stop).
3. **Owner revision** — watched becomes indicator-only row tint.
4. **Debloat swarm** — 4 new read-only subagents (dead code, duplication,
   UX bloat, latent wrongs) → owner chose Phase 1 only → executed.
5. **Stage 9 release** — readiness audit → bump `1.2.6+12` → push → CI →
   standard manual packaging → checksum re-verification by re-download.

What was **not** exercised: Stages 0/1 (Scribe interview — project spec
predates TAM; `references/scribe-protocol.md` never loaded),
Stage 2 one-shot build, Stage 5 as a separate pass (folded into fix
rounds), `webtap.py`, mobile-mcp, and the scripts `gate-check.py`,
`spec-diff.py`, `verify-spec-outputs.sh` (see §4 — their non-use is
itself a finding). Token cost of this session was **not metered**
(honest gap, see §6).

---

## 1. Scorecard

| TAM element | Verdict | One-line evidence |
|---|---|---|
| Context Law (swarm vs solo) | ✅ Works | 4 read-only audits in parallel produced the exact root-cause chain for the re-notify bug; all implementation stayed solo/sequential |
| Sequencing Law | ✅ Works, with compression | Today ran audit→fix→device→revise→debloat→release in one day; order was never violated, phases were just short |
| Gate Law | ⚠️ Works manually, tool unused | Findings were spot-verified in main context (grep counts, device repro) — but `gate-check.py` was never run (see §4.1) |
| Artifact Law | ✅ Works | Spec amendments, AGENTS.md stage notes, and per-round evidence docs carried all context; no load-bearing decision lived only in chat |
| Freeze Law | ⚠️ Partial fit | Dated, attributed amendments to the legacy single-file spec worked; `spec-diff.py` does not fit that layout (see §4.2) |
| Stop Law | ✅ Works | Each swarm stopped at its axis; debloat stopped at a report + owner scope choice instead of deleting eagerly |
| Ownership Law | ✅ Works | Owner gated scope (Phase 1 only), version/release, signing posture, and even reversed a feature design (indicator-only) — all respected |
| Stages 4/5 swarms | ✅ High value | Found: seeding-before-restore ordering bug, manual-cookie non-injection (NET-01), banner-adjacent wrongs, ~380 lines of duplication |
| Stage 7 target test | ✅ Highest value per hour | Found the banner-Stop defect unit tests cannot see; verified notification behavior that only exists across process restarts |
| Stage 9 release | ⚠️ Works, ceremony under-specified | "Standard" packaging had to be reverse-engineered from the previous GitHub release (see §3.4) |
| `uitap.py` driver | ⚠️ Good core, sharp edges | See §3 — 7 concrete traps hit in one day |
| Scribe (Stages 0/1) | ❓ Untested here | Brownfield project; cannot judge. Its tooling assumptions are assessed in §4.2 |

## 2. What TAM caught that ordinary dev would likely have missed

- **Notification root cause.** The bug was an *ordering* interaction
  (subscribe-before-restore burning a seeding flag) plus native
  notification-ID pile-up. A focused bugfix pass would plausibly have
  "fixed" only the native side and shipped the flood anyway. The swarm's
  chain-of-evidence format forced the full trace.
- **Stream banner Stop defect.** Invisible to unit tests (logic reads
  correct); visible only to hands-on Stage 7 with a discriminator test
  (in-app Stop ×5 failed vs notification Stop worked — service
  `dumpsys`-verified). This is the Stop Law / Stage 7 argument made flesh.
- **Debloat wrongs.** Keep-alive `start()` swallowing only timeouts
  (native errors kill healthy streams), notification Stop silently
  aliasing Pause, TaskRegistry overwriting recoverable files without
  quarantine — none were on any backlog; the debloat lens surfaced them
  as bycatch.
- **Cross-agent disagreement as signal.** The state audit recommended
  auto-mark-on-play; the design audit recommended against it. Gate Law
  forced adjudication instead of averaging, and the owner later settled
  it with the indicator-only revision. Disagreement was information.

## 3. Driver (`uitap.py`) friction — bugs/traps hit in one day

All reproducible; severities are tester-impact, not app-impact.

1. **IME covers the nav bar; `tap` doesn't hide it (High).** With the
   soft keyboard open, taps at nav-bar coordinates hit keys. `swipe`
   hides IME by default (`--no-hide-ime` flag documents this), `tap`
   apparently does not. Symptoms look like "tab doesn't respond" —
   a false app-defect signal. Fix: hide IME before `tap` too, or warn.
2. **First-match substring is dangerous on Android (High).** The bridge
   documents the Android/webtap parity trap, but it still bit: a
   `tap "Watchlist"` intended for the tab matched a card's
   *Remove from Watchlist* button first and toggled user data.
   webtap refuses ambiguous matches; uitap silently takes the first.
   At minimum: print match count + chosen bounds prominently (it does
   print coordinates — buried), or add `--strict` opt-in.
3. **Flutter semantics suffixes (`Tab 2 of 4`) break exact matches
   (Medium).** `tap --exact "Downloads"` misses; the label is
   `Downloads Tab 2 of 4`. Universal in Flutter apps — the help text
   could say so, and `find` misses could hint "similar labels: …".
4. **No authorization guidance (Medium).** Fresh shell → device
   `unauthorized` until `ADB_VENDOR_KEYS=~/.android` was set
   (driver inherits env but doesn't check/explain). One line in
   `--help`/error output would save the first-run stall.
5. **No notification-shade verb (Medium).** Verifying "0 completion
   notifications" required raw `adb dumpsys notification | grep -c`
   — workable but outside the driver contract, and
   `cmd notification dismiss_all` doesn't exist on this Android
   version, so baseline-clearing wasn't possible via adb either.
   A `notifications` read verb (count/list by app) belongs in scope.
6. **Scroll ergonomics (Low).** `scroll-to --direction down` semantics
   and swipe start-point sensitivity (swipes starting on the header
   are no-ops) cost several probes. Documenting "start inside the
   scrollable" and direction with an example would help.
7. **Screenshot weight (Low).** Full-res PNGs: 19 shots ≈ 12 MB
   committed as evidence. A `--scale` option (e.g. 50%) would keep
   receipts legible at a fraction of the repo cost.

Positives worth keeping: `wait-stable` (tree-hash settle detection is
the right primitive), `shot`, `dump-labels`, `--topmost/--nth`, and the
exit-code contract all behaved as documented.

## 4. Tooling gaps (scripts that exist but weren't usable mid-flow)

### 4.1 `gate-check.py` — never run (friction: format mismatch)

SKILL.md says: before auto-accepting swarm findings, run
`gate-check.py` (needs `id`, `class`, `author`, `decision` per finding).
In practice, subagent findings arrive as prose tables without those
fields; reformatting them into JSON mid-flow to satisfy the gate felt
like clerical overhead, so I verified by hand (grep counts, device
repro, re-reads) — which worked, but is exactly the unrecorded
judgment call the script exists to prevent. Suggestions: (a) put the
required finding schema *in the swarm brief template* so agents emit
gate-check-ready output directly; (b) accept the markdown-table form
the skill already mentions, with a worked example.

### 4.2 Freeze tooling assumes TAM's own spec layout

`verify-spec-outputs.sh` / `spec-diff.py` target the three-file
`spec/` layout. This project has a 1,400-line legacy single-file spec
with dated in-place amendments — amendments worked fine manually
(attributed, dated, superseding), but neither script can check them.
Brownfield adoption is TAM's likely common case (most real projects
aren't greenfield), so either the scripts need a single-file mode or
SKILL.md should say explicitly: "on legacy specs, amendment discipline
is manual; scripts are N/A." Currently that judgment is implicit.

### 4.3 Stage 9 ceremony is thinner than Stages 4–8

The release brief is one line ("bump, tag, CI release, notes,
evidence"), but this repo's *standard* is implicit knowledge:
manual packaging (CI comment says so), 4 named assets, `.sha256`
sidecars in `sha256sum` format, annotated tag, Android-Debug signing
(matching prior releases — discoverable only by downloading v1.2.5 and
running `apksigner`). I reverse-engineered all of it from the previous
release. TAM should either (a) ship a release-packaging checklist that
asks "what did the last release ship?" as step one, or (b) state
plainly that Stage 9 format is project-defined and must be captured
in the project's AGENTS.md at first release. The signing-identity
ceremony warning ("Do not release without…") also deserves a
brownfield footnote: some projects standardize on debug signing;
the ceremony should ask which, not assume.

### 4.4 No resource-hygiene guidance (build daemons)

Nothing in TAM mentions Gradle/JVM daemon lifecycle. On this
8 GB host the project already caps heap/workers in
`gradle.properties`, yet daemons survived interrupted builds twice
and the *user* had to remind the agent to kill Gradle after compiles
(twice). A one-line harness note ("after any build, stop daemons;
verify none running") in the target-bridge or gates section would
save real RAM on small dev hosts. Related: no guidance on when *not*
to build (e.g. reuse artifacts, `--no-pub`) — added value, small text.

## 5. Process observations

- **Swarm overlap tax.** Two audits independently found the
  notification-Stop mislabel; three found the phantom watchlist
  fields. Distinct axes are supposed to prevent this; in practice
  "wrongs" leak across every lens. Est. ~15% duplicated finding mass.
  Acceptable for the safety it buys, but axis briefs could explicitly
  deconflict ("UX audit: ignore code-level wrongs").
- **Agent line-references were reliable.** Every load-bearing claim I
  spot-checked (grep counts, file:line) held up. One agent's
  "no classic hangs remain" summary needed the NET-03 footnote it
  itself provided — self-hedging worked.
- **Evidence volume vs repo cost.** Per-round evidence docs (now
  5+ files) + screenshots are the project's memory and were genuinely
  load-bearing (release certification, defect repro). But AGENTS.md's
  stage-history wall is becoming a context tax every session pays;
  it wants an index/archive split at some point. TAM's Artifact Law
  doesn't warn about artifact *accumulation* costs.
- **Owner-as-gate worked exactly as designed.** Every irreversible
  step (scope of debloat, version bump, push, publish) waited for an
  explicit human word, twice in the form of a forced-choice question
  that measurably improved outcomes (Phase-1-only debloat).
- **Compression risk.** Audit→fix→device→release in one day is TAM
  with the fat trimmed; it worked because the codebase was already
  hardened by prior rounds. On a younger codebase this pace would
  have shipped the banner defect *and* missed it — Stage 7 earning
  its keep late in the day is the cautionary tale.

## 6. Unmetered / untested (honest holes in this very review)

- Token and wall-clock cost of the 4-agent rounds were not metered;
  TAM's own "record what was not metered" rule applies to this review.
- mobile-mcp, `webtap.py`, `flow` verb, Stages 0–3: not exercised.
- The banner-Stop root cause is *localized* (session lock vs stale
  provider instance) but not proven — Stage-8 diagnosis pending.

## 7. Recommendations for TAM (prioritized)

**P0 — small text/driver changes, high friction saved**
1. `tap` hides IME by default (parity with `swipe`); document it.
2. Swarm brief template emits gate-check-ready findings
   (`id/class/author/decision`); worked example in SKILL.md.
3. One-line harness note: stop build daemons after compiles.
4. `uitap` miss-hints: on no-match, list nearest labels; on
   multi-match substring, print match count + warning.

**P1 — contract clarifications**
5. Brownfield note: legacy single-file specs → manual amendment
   discipline; scripts N/A (or add single-file mode later).
6. Stage-9 checklist: "mirror the previous release's asset set/naming/
   signing first; where is that recorded?" + ask which signing
   standard the project uses.
7. `uitap` gains a `notifications` read verb; help mentions
   `ADB_VENDOR_KEYS` on `unauthorized`.

**P2 — polish**
8. `--scale` for `shot`; axis-deconfliction line in swarm briefs;
   artifact-accumulation guidance (archive stage history yearly);
   meter subagent spend in evidence bundles.

## 8. Verdict

As a beta tester: **I would keep using TAM on this project, and I
would not run a release without its Stage 7.** The laws earned their
keep today — context topology found a bug class (ordering +
notification identity) that solo debugging had already "fixed" once
(C1-04) and missed; gates converted two agent disagreements into
owner decisions instead of coin flips; evidence files made the
release auditable end-to-end. The friction is real but located
exactly where a beta should expect it: driver edges (IME, first-match,
semantics suffixes), scripts whose input format nobody produces
mid-flow, and brownfield assumptions in the freeze/release tooling.
None of it blocked a correct outcome; all of it cost time that
P0/P1 fixes above would mostly eliminate.

*TAM is a working method with beta-grade tooling edges, not the
reverse — which is the right way round.*
