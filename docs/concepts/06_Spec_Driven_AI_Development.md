# Spec: Spec-Driven AI Development (The Artifact Method)

**ID:** CONCEPT-006
**Date:** 2026-10-22
**Novelty:** Novel pipeline combination (TDD + BDD + AI audit + evidence trails)
**Status:** Production-proven (PaheBatcher Mobile, 54 defects caught)

---

## 1. Problem

AI-assisted development without structure produces:
- Code that "looks right" but has subtle race conditions
- No evidence of correctness ("it works" ≠ proof)
- Scope creep (AI adds features nobody asked for)
- Undocumented assumptions (what does this code actually guarantee?)

**Root cause:** No contract between human intent and AI implementation.

## 2. Solution

A **spec-first pipeline** where the human owns the contract, AI implements,
and evidence proves correctness.

### Core Principle

> "A clear enough contract makes implementation a commodity."

The **spec is the asset**, not the code. Code is a replaceable output of a
clear specification.

## 3. Pipeline Stages

```
0. Elicitation    → Decision log, drafted spec (human + web AI interview)
1. Contract       → Normative spec + acceptance criteria (human freezes)
2. One-shot build → Working app (AI implements from spec)
3. Hiccup triage  → Obvious defects fixed (human uses the app)
4. Audit swarm    → Findings → fix round (2 read-only AI subagents)
5. Design swarm   → Findings → polish round (2 read-only AI subagents)
6. Solo ship      → Signed artifacts, CI, README, release
7. Device test    → Black-box acceptance + evidence bundle
8. Fix loop       → Diagnosed + fixed defects
9. Re-release     → Version bump, tag, release notes
```

## 4. Stage Details

### Stage 0: Elicitation

**Human asks web AI:**
> "Here is my idea: <idea>. Ask me about 30 forced-choice questions, each
> with an expert-default option. Keep asking new rounds until you run out."

Then:
> "Using The_Artifact_Method.md as the template, draft the specification."

**Output:** Decision log + drafted spec.

### Stage 1: Contract

Human reviews and freezes the spec. Amendments are deliberate and
attributed (dated, named).

**Output:** Normative spec with RFC 2119 language (MUST, SHALL, SHOULD, MAY).

### Stage 2: One-Shot Build

**Brief:** "create this application from <SPEC>; do not push it yet"

AI implements the entire app from the spec. No iterative prompting.

**Output:** Working app, committed locally.

### Stage 4: Audit Swarm

**Brief:** "scan the codebase for anomalies/bugs/needed adjustments; use 2
read-only subagents"

Two parallel AI agents scan for defects. Output is a findings table.

**Law:** Context Law — swarm for read-mostly analysis; solo for stateful,
irreversible work.

### Stage 7: Device Test

**Brief:** "start testing the app"

Human tests on real hardware. Evidence bundle: numbered screenshots, test
notes, raw outputs.

**Rule:** No claim without a receipt. "It works" is not evidence.

## 5. Evidence Rules

| Rule | Rationale |
| :--- | :--- |
| Zero-issue static analysis is a precondition | Not a goal |
| Every "done" has receipts | Screenshots, test outputs, checksums |
| Distinguish harness artifacts from app defects | Don't "fix" driver bugs |
| Record open loops honestly | What was NOT tested |
| Never log secrets | Only presence and names |

## 6. Laws

| Law | Statement |
| :--- | :--- |
| **Context Law** | Swarm for read-mostly analysis; solo for stateful/irreversible |
| **Sequencing Law** | Correctness → design → deploy → test → fix → re-release |
| **Gate Law** | Auto-accept agent output only when gates are strong |
| **Artifact Law** | Context lives in files (spec, AGENTS.md), not chat prompts |
| **Freeze Law** | Spec frozen before build; amendments deliberate and attributed |
| **Stop Law** | A stage ends when its axis is settled, not when output stops |
| **Ownership Law** | Human owns product decisions: brand, license, scope, acceptance |

## 7. Defect Taxonomy (from PaheBatcher)

| Source | Defects Found | Example |
| :--- | :--- | :--- |
| Handoff spec (pre-audit) | 18 (D-01..D-18) | Stale run mutation, pause leaving running=true |
| Audit swarm (2 agents) | 36 (N1..N36) | Registry load wipe, transport race |
| Device testing | ~10 | Isekai Izakaya infinite loading |
| **Total** | **54** | **in ~4,200 lines of code** |

## 8. Use Cases Beyond This App

1. **Any AI-assisted project** where human orchestrates, AI implements
2. **Regulated industries** (medical, aerospace) requiring evidence trails
3. **Open source** with AI contributions (curl_cffi's AI policy)
4. **Education** (teach spec-first development)
5. **Startups** (rapid prototyping with quality guarantees)

## 9. Anti-Patterns

| Anti-Pattern | Why It's Wrong |
| :--- | :--- |
| "Fix this bug" without context | AI guesses; no evidence |
| Iterative prompting without spec | Scope creep, undocumented assumptions |
| Accepting AI output without tests | "It looks right" ≠ correct |
| Pushing without evidence | No receipts, no trust |
| Polishing before auditing | Waste of time on unverified code |

## 10. References

- Kent Beck, "Test-Driven Development" (1999)
- Dan North, "Introducing BDD" (2006)
- Gojko Adzic, "Specification by Example" (2011)
- RFC 2119 (normative language)
- curl_cffi AI policy: https://github.com/lexiforest/curl_cffi
- PaheBatcher evidence: `docs/P0_EVIDENCE.md` through `docs/P3_5_EVIDENCE.md`
