# TECHNICAL SPECIFICATION

## PaheBatcher Mobile — Flutter Android Port

---

### PART 0 — DOCUMENT CONTROL

| Field                  | Value                                                                                   |
| :--------------------- | :-------------------------------------------------------------------------------------- |
| **Document ID**        | PBM-SPEC-001                                                                            |
| **Title**              | PaheBatcher Mobile — Technical Specification                                            |
| **Version**            | 1.3 (Implemented — v1.2.4 released; swarm fix round 2026-12-07)                         |
| **Status**             | Frozen; amendments appended in place with dates                                         |
| **Target Platform**    | Android 14 (API 34), minSdk 24, compileSdk 35                                           |
| **Framework**          | Flutter 3.41.7 (pinned in CI/local; newer forces AGP 9, rejected by flutter_inappwebview_android 1.1.3) / Dart ^3.11.5 |
| **Upstream Reference** | `smolfiddle/pahebatcher` (Python 3.11+)                                                 |
| **Brand Asset**        | `assets/logo/colored_logo.svg`, `assets/logo/pahebatcher.svg` (credit: u/HellHarbinger) |
| **Classification**     | Internal — Engineering                                                                  |

**Revision History**

| Version | Date | Author       | Change                                  |
| :------ | :--- | :----------- | :-------------------------------------- |
| 0.1     | —    | Research     | Dependency discovery, risk sweep        |
| 0.5     | —    | Research     | HLS engine + Cloudflare strategy locked |
| 1.0     | —    | Architecture | Full specification                      |
| 1.1     | 2026-10-21 | smolfiddle | P3/P4 device amendments: external player, main-isolate engine, watchlist manual slice |
| 1.2     | 2026-12-01 | smolfiddle | Owner-safe deletes, proxy re-resolve, startup clearance gate, local posters, watchlist check V1 (FR-8.2/8.3 descope reversed) |
| 1.3     | 2026-12-07 | smolfiddle | Swarm fix round: 79 findings from the 4-agent TAM audit (downloads/network/state/UX/build) — see docs/FEEDBACK_FIX_EVIDENCE_2026-12-07.md and the 2026-12-07 amendments in §6.5/§8.4/§9.2. Body-text drift (framework pins, dependency appendix, manifest summary, test-layer reality) corrected to match the shipped code. |

**Normative Language:** This document uses RFC 2119 keywords — **MUST**, **SHALL**, **SHOULD**, **MAY** — with their standard meanings.

---

### PART 1 — INTRODUCTION

#### 1.1 Purpose

This document specifies the complete design, requirements, architecture, and delivery plan for **PaheBatcher Mobile**, a native Android application built with Flutter that reproduces the functionality of the upstream `pahebatcher` command-line tool. It is the authoritative reference for implementation, testing, and acceptance.

#### 1.2 Scope

The specification covers: domain modelling, subsystem design (Cloudflare, HLS engine, foreground service, playback, storage), functional and non-functional requirements, Android platform configuration, UX, testing, release, and risk management. It does **not** cover iOS (explicitly deferred) or the licensing/distribution of copyrighted media.

#### 1.3 Intended Audience

Flutter engineers, Android platform engineers, QA engineers, product owners, and security reviewers.

#### 1.4 Definitions

| Term                   | Definition                                                                                   |
| :--------------------- | :------------------------------------------------------------------------------------------- |
| **HLS**                | HTTP Live Streaming — segmented media delivery via `.m3u8` manifests                         |
| **Segment**            | A single `.ts` (or `.m4s`) media chunk referenced by an HLS manifest                         |
| **Kwik**               | The video host used by AnimePahe; serves eval-packed JavaScript that resolves to an M3U8 URL |
| **Clearance**          | The `cf_clearance` cookie issued by Cloudflare upon solving a challenge                      |
| **Prefetch Pipeline**  | The two-stage concurrency model where stream URL resolution runs ahead of segment download   |
| **Artifact**           | Any persistent file (segment, manifest, cookie jar, log) that survives process death         |
| **Isolate**            | Dart's unit of parallelism with its own memory heap                                          |
| **Foreground Service** | Android service with a persistent notification, protected from process death                 |

#### 1.5 References

- Upstream `pahebatcher` source (Python modules: `downloader.py`, `solver.py`, `extract/*`, `store.py`, `stream.py`, `config_manager.py`)
- `lm_video_download` — HLS engine package
- `flutter_foreground_task` — foreground service
- Native platform channel (`MainActivity.kt`) — MediaStore publish/find/delete, external-player intents, notifications
- External players (mpv preferred) — playback; in-app playback descoped 2026-10-21
- `flutter_inappwebview` — WebView + native CookieManager
- `Pal-droid/Animepahe-API` — scraping reference implementation

---

### PART 2 — PRODUCT OVERVIEW

#### 2.1 Problem Statement

The upstream CLI is desktop-first: it depends on Docker/FlareSolverr for Cloudflare, MPV for playback, and a local filesystem for segment storage. None of these are available or appropriate on Android 14. Mobile users need the same core capability — **batch download with crash-resilient segment recovery and reliable stream playback** — using mobile-native infrastructure.

#### 2.2 Vision

> _"The same reliability guarantees as the CLI, wearing a mobile shell."_

The app shall preserve the three defining traits of upstream:

1. **Segment-level crash recovery** — a download interrupted at 90% resumes from the exact segment, never from zero.
2. **Concurrent prefetch pipeline** — stream URL resolution runs ahead of downloads, decoupling network latency from throughput.
3. **Seamless audio-variant switching** — SUB/DUB selection without restarting playback.

#### 2.3 Personas

| Persona            | Description                                 | Key Needs                                                          |
| :----------------- | :------------------------------------------ | :----------------------------------------------------------------- |
| **The Binger**     | Downloads entire seasons on Wi-Fi overnight | Batch queue, background reliability, resume after interruption     |
| **The Streamer**   | Watches immediately without downloading     | Instant playback, quality switching, track selection               |
| **The Archivist**  | Maintains a library, uses watchlist         | Watchlist automation, export to public storage, session management |
| **The Power User** | Provides manual cookies, tweaks concurrency | Manual `cf_clearance` entry, advanced settings, debug logs         |

#### 2.4 Key Differentiators vs. Generic Downloaders

- Atomic segment writes with a persistent manifest → **no corrupt partial files**.
- Two-stage prefetch → **higher throughput** on latency-bound networks.
- Native Cloudflare challenge handling with manual fallback → **operates where generic tools fail**.

#### 2.5 Success Metrics

| Metric                                                         | Target                                       |
| :------------------------------------------------------------- | :------------------------------------------- |
| Download completion rate (interrupted → resumed to completion) | ≥ 99%                                        |
| Segment loss on process kill                                   | 0 segments (atomic writes)                   |
| Time-to-first-playback (stream mode)                           | ≤ 8 s on 4G                                  |
| Crash-free sessions                                            | ≥ 99.5%                                      |
| Cloudflare clearance success (in-app WebView)                  | ≥ 85% of attempts; 100% with manual fallback |

---

### PART 3 — SCOPE

#### 3.1 In Scope

- Cloudflare challenge solving (WebView) + manual cookie fallback
- AnimePahe search, episode listing, SUB/DUB discovery
- Kwik unpacker + M3U8 resolution (Dart port)
- HLS download engine: parallel segments, AES-128, atomic writes, resume
- TS → MP4 remux
- Foreground-service background downloads (Android 14 `dataSync`)
- Streaming playback with audio-track switching
- Watchlist automation
- Session/library management
- Export to public MediaStore
- Config persistence
- Branding (logo, launcher, splash)

#### 3.2 Out of Scope (v1.0)

- iOS
- In-app torrent/peer sources
- Account systems or cloud sync
- Automatic subtitle OCR/translation
- DRM-protected content
- Desktop build

#### 3.3 Assumptions

| ID  | Assumption                                                             | Impact if False                                         |
| :-- | :--------------------------------------------------------------------- | :------------------------------------------------------ |
| A1  | `lm_video_download` exposes segment-level hooks for atomic writes      | Fork/extend package (medium effort)                     |
| A2  | AnimePahe's Cloudflare config is solvable by a standard WebView        | Manual fallback becomes primary path                    |
| A3  | HLS manifests expose multiple audio renditions for SUB/DUB             | Track switching degrades to URL-level variant selection |
| A4  | `flutter_foreground_task` supports two-way isolate messaging on API 34 | Fallback to platform channel + WorkManager hybrid       |

#### 3.4 Constraints

- **C1** — Android 14 requires `foregroundServiceType="dataSync"` for downloads.
- **C2** — `cf_clearance` is bound to **IP + User-Agent**; mismatches invalidate it.
- **C3** — Scoped storage: direct writes to `/sdcard/Download` are restricted; use MediaStore or app sandbox.
- **C4** — No Docker/FlareSolverr on-device; Cloudflare must be solved via WebView.

#### 3.5 External Dependencies

| Dependency                | Type             | Criticality |
| :------------------------ | :--------------- | :---------- |
| AnimePahe (site)          | External service | Critical    |
| Cloudflare                | External service | Critical    |
| Kwik (video host)         | External service | Critical    |
| `lm_video_download`       | Flutter package  | Critical    |
| `flutter_foreground_task` | Flutter package  | Critical    |
| External player (mpv/VLC/…) | User-installed app | High      |
| `flutter_inappwebview`    | Flutter package  | Critical    |

---

### PART 4 — SYSTEM ARCHITECTURE

#### 4.1 Architectural Principles

1. **Layered isolation** — Presentation → Service → Data → Domain; dependencies point inward.
2. **Isolate for I/O** — all heavy work (downloads, remux) runs outside the UI isolate.
3. **Files as source of truth** — task state is persisted as JSON artifacts; the in-memory model is a cache.
4. **Fail-safe by default** — every network operation has a bounded retry and a terminal error state.
5. **Never trust the model's self-verification** — gates use independent checks (relevant to any AI-assisted dev).

#### 4.2 High-Level Topology

```
┌──────────────────────────────────────────────────────────────┐
│                    PRESENTATION (UI Isolate)                  │
│  Search · Detail · Downloads · Player · Watchlist · Settings  │
└───────────────┬──────────────────────────────────────────────┘
                │ Riverpod providers / Stream subscriptions
┌───────────────▼──────────────────────────────────────────────┐
│                       SERVICE LAYER                          │
│  DownloadService (port) · PlaybackService · NotifyService    │
└───────┬────────────────────┬───────────────────────┬─────────┘
        │ Isolate ports      │                      │
┌───────▼─────────┐  ┌───────▼──────────┐  ┌────────▼────────┐
│ Foreground      │  │ Playback Isolate │  │ Platform        │
│ Service Isolate │  │ (media_kit)      │  │ Channels        │
│ (downloads)     │  │                  │  │ (MediaStore)    │
└───────┬─────────┘  └───────┬──────────┘  └────────┬────────┘
        │                    │                      │
┌───────▼────────────────────▼──────────────────────▼─────────┐
│                        DATA LAYER                             │
│  AnimePaheRepository · CloudflareRepository · DownloadRepo   │
│  ConfigRepository · WatchlistRepository · SessionRepo        │
└───────────────────────────┬──────────────────────────────────┘
                            │
┌───────────────────────────▼──────────────────────────────────┐
│                       DOMAIN LAYER                            │
│  Models · Invariants · Policies (retry, naming, remux)       │
└──────────────────────────────────────────────────────────────┘
```

#### 4.3 Concurrency & Isolate Model

| Workload                        | Where                               | Rationale                                          |
| :------------------------------ | :---------------------------------- | :------------------------------------------------- |
| UI rendering                    | Main isolate                        | Required                                           |
| HTTP scraping (search/episodes) | Main isolate via `dio` (async)      | Lightweight; avoids port overhead                  |
| Stream URL resolution (Kwik)    | Main isolate (async)                | CPU-light, network-bound                           |
| Segment downloading             | **Foreground service isolate**      | Survives app backgrounding; mandated by Android 14 |
| MP4 remux                       | **Worker isolate** (inside service) | CPU-heavy; must not block                          |
| Playback                        | **Playback isolate** (`media_kit`)  | libmpv is native; runs off main                    |

#### 4.4 Key Data Flows

**Flow A — Resolve → Download (Prefetch Pipeline)**

```
User taps "Download Season"
        │
        ▼
DownloadRepository.enqueue(episodes)
        │
        ▼
ForegroundService.start(taskIds)
        │
        ├─▶ [Resolver Worker] ──▶ Kwik unpack ──▶ M3U8 URL ──▶ StreamInfo
        │         │  resolve_ahead buffer (bounded queue, default 3)
        │         ▼
        ├─▶ [Download Worker × N] ──▶ fetch segment ──▶ decrypt ──▶ atomic write
        │         │
        │         ▼
        ├─▶ [Assembler] ──▶ remux TS→MP4 ──▶ move to library
        │
        ▼
Progress events → port → UI dashboard
```

**Flow B — Cloudflare Clearance**

```
App launch / 403 detected
        │
        ▼
CloudflareRepository.ensureClearance()
        │
        ├─ Cookie jar valid? ──▶ yes ──▶ continue
        │
        ▼ no
ChallengeScreen (InAppWebView)
        │
        ├─ onLoadStop: URL left challenge path?
        │        │ yes
        │        ▼
        ├─ CookieManager.getCookies(url)
        ├─ Extract cf_clearance + capture User-Agent
        ├─ Persist to secure storage
        └─ Continue original request
```

---

### PART 5 — DOMAIN MODEL

#### 5.1 Entity Relationship Overview

```
Anime 1──* Episode
Episode 1──1 StreamInfo (per audio variant)
DownloadTask *──1 Episode
DownloadTask 1──* SegmentRecord
WatchlistEntry 1──1 Anime
```

#### 5.2 Core Entities (Target Dart Interfaces)

```dart
// ---- Identity & metadata ----
class Anime {
  final String sessionId;        // AnimePahe internal id
  final String title;
  final String? posterUrl;
  final Uri pageUrl;
  final int? totalEpisodes;
  // NOTE (2026-12-07): no audio field on Anime — audio lives on releases
  // (AnimeRelease.audio) and series availability (AnimeDetail.availableAudio).
}

class Episode {
  final String sessionId;
  final int number;
  final String title;
  final Uri pageUrl;
  final Duration? duration;
  final DateTime? airedAt;
}

enum AudioVariant { sub, dub, hardsub }

class StreamInfo {
  final Uri m3u8Url;
  final AudioVariant audio;
  final Map<String, String> headers;   // UA + Referer bound at resolution time
  final DateTime resolvedAt;
  final Duration? ttl;                 // CDN token lifetime
  final List<QualityLevel> qualities;
}

class QualityLevel {
  final String label;      // "1080p"
  final int bandwidth;     // bits/s
  final Uri playlistUri;   // media playlist
  final int? width, height;
}

// ---- Download lifecycle ----
enum TaskState {
  queued, resolving, downloading, assembling, completed,
  paused, failed, cancelled
}

class DownloadTask {
  final String taskId;              // UUID
  final Episode episode;
  final AudioVariant audio;
  final String qualityLabel;
  final TaskState state;
  final int totalSegments;
  final int completedSegments;
  final int failedSegments;
  final Uri? outputPath;
  final String? lastError;
  final DateTime createdAt, updatedAt;
}

class SegmentRecord {
  final int index;
  final Uri sourceUri;
  final int byteLength;
  final String checksum;   // sha256 of ciphertext or plaintext
  final SegmentState state; // pending | done | failed
}
```

#### 5.3 Invariants

| ID    | Invariant                                                                                                   |
| :---- | :---------------------------------------------------------------------------------------------------------- |
| INV-1 | A `DownloadTask` in `completed` state MUST have `outputPath` pointing to a valid, non-zero-length MP4.      |
| INV-2 | `completedSegments + failedSegments ≤ totalSegments` at all times.                                          |
| INV-3 | A segment file in the store MUST be fully written (atomic rename complete) before it is recorded as `done`. |
| INV-4 | `StreamInfo.headers` MUST include the exact `User-Agent` used during clearance.                             |
| INV-5 | `cf_clearance` MUST NOT be logged or written to unencrypted logs.                                           |

---

### PART 6 — FUNCTIONAL REQUIREMENTS

Requirements are traceable and testable. Each carries an ID.

#### 6.1 Onboarding & Configuration

| ID     | Requirement                                                                                                                                                                                            |
| :----- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| FR-1.1 | On first launch, the app SHALL present a brief onboarding explaining the Cloudflare requirement and legal disclaimer.                                                                                  |
| FR-1.2 | The app SHALL persist configuration to a versioned JSON file in the app documents directory.                                                                                                           |
| FR-1.3 | Configuration SHALL include: `quality`, `audioLang`, `maxParallel`, `hlsWorkers`, `outputDir`, `keepTemp`, `resolveAhead`, `cacheTtl`, `autoRetry`, `clearanceTtl`, `manualCookie`, `manualUserAgent`. |
| FR-1.4 | Changing `maxParallel` or `hlsWorkers` SHALL apply to newly queued tasks only (running tasks retain their original settings).                                                                          |
| FR-1.5 | The app SHALL validate config on load and fall back to defaults for any invalid key, logging the substitution.                                                                                         |

#### 6.2 Cloudflare & Session

| ID     | Requirement                                                                                                          |
| :----- | :------------------------------------------------------------------------------------------------------------------- |
| FR-2.1 | When a request returns HTTP 403 or a challenge page, the app SHALL launch the challenge WebView.                     |
| FR-2.2 | The WebView SHALL capture the `cf_clearance` cookie via native `CookieManager` after the challenge is solved.        |
| FR-2.3 | The app SHALL capture and store the exact `User-Agent` used in the WebView and reuse it for all subsequent requests. |
| FR-2.4 | Clearance SHALL be persisted to secure storage and reused until expiry or a 403.                                     |
| FR-2.5 | The app SHALL provide a settings screen to manually input `cf_clearance` and `User-Agent`.                           |
| FR-2.6 | Manual values SHALL take precedence over WebView-derived values when both exist.                                     |
| FR-2.7 | If clearance cannot be obtained, the app SHALL present an actionable error with a link to the manual-entry screen.   |

#### 6.3 Search & Discovery

| ID     | Requirement                                                                                           |
| :----- | :---------------------------------------------------------------------------------------------------- |
| FR-3.1 | The app SHALL query AnimePahe search and display results with title, poster, year, and episode count. |
| FR-3.2 | Search SHALL be debounced (≥ 300 ms) and cancellable.                                                 |
| FR-3.3 | Results SHALL be cached with a TTL (default 15 min) to reduce requests.                               |

#### 6.4 Episode Browsing

| ID     | Requirement                                                                                       |
| :----- | :------------------------------------------------------------------------------------------------ |
| FR-4.1 | Opening an anime SHALL list episodes in descending order by default, with a toggle for ascending. |
| FR-4.2 | The app SHALL display available audio variants (SUB/DUB) per anime and per episode.               |
| FR-4.3 | Episode listing SHALL paginate transparently, prefetching the next page on scroll threshold.      |
| FR-4.4 | Episodes already downloaded SHALL be visually marked with a completed badge.                      |

**Amendment 2026-10-20 (approved during P3).** The episode list SHALL open in
ascending order (episode 1 first) by default; the order toggle remains. The
release feed can list the same episode once per audio session, so the list SHALL
show one row per episode and expose audio choice through the header chips and
the episode action sheet.

**Amendment 2026-12-10 (smolfiddle, user-feedback round).** FR-4.5: episodes
SHALL carry a persisted watched marker, independent of the FR-4.4 downloaded
badge. Identity is the normalized series title plus episode number
(audio/edition/session independent, so marks survive session rotation and
apply across SUB/DUB). The marker SHALL show in every episode list (anime
detail and the downloads series page), SHALL be toggleable manually per
episode (episode action sheet, downloads-series eye toggle, and select-mode
bulk toggle on the detail screen), and SHALL be set automatically when a
downloaded episode or a stream successfully opens in the external player
("started playing" semantics — the external player exposes no finish signal,
and the manual toggle reverses an accidental mark). A failed player open
SHALL NOT mark. Watched state is a presentation convenience only: it SHALL
NOT affect watchlist-check planning, which keeps its own downloaded-history.

**Amendment 2026-12-10 (smolfiddle, later same day; supersedes the manual-
toggle sentences of FR-4.5 above).** Watched SHALL be an indicator only, not
a user-toggled state: there is no manual mark/unmark control anywhere
(episode sheet, downloads eye toggle, and select-mode bulk toggle are
removed — AniList remains the owner's deliberate tracking surface). The
marker SHALL render as a tinted episode row (primary-container row color
with an inverted episode-number badge, plus the `Watched` subtitle word so
it is never color-only). Marks SHALL be set solely when the user actually
plays a downloaded episode or streams one (successful external-player
open, as before).

#### 6.5 Download Orchestration

| ID     | Requirement                                                                                                               |
| :----- | :------------------------------------------------------------------------------------------------------------------------ |
| FR-5.1 | Users SHALL be able to queue a single episode, a range, or all episodes.                                                  |
| FR-5.2 | The orchestrator SHALL run a prefetch resolver ahead of downloaders, bounded by `resolveAhead`.                           |
| FR-5.3 | `maxParallel` SHALL bound the number of concurrent episode downloaders.                                                   |
| FR-5.4 | `hlsWorkers` SHALL bound the number of concurrent segment fetches per episode.                                            |
| FR-5.5 | Failed segments SHALL be retried with exponential backoff (base 1 s, jitter, max 5 attempts) when `autoRetry` is enabled. |
| FR-5.6 | A task SHALL be cancellable at any time; cancellation SHALL leave the store recoverable.                                  |
| FR-5.7 | Users SHALL be able to pause and resume a task.                                                                           |
| FR-5.8 | On process restart, tasks found in `downloading` or `assembling` state SHALL be offered for resume.                       |

**Amendment 2026-11-03 (approved fix round).** The batch path SHALL determine
audio from the series-level play-page availability, not only the release
feed's `audio` field. When the requested audio is available, the task SHALL
keep the episode's play URL and request that audio; the resolver SHALL fail a
task with a clear "requested audio not available" error rather than
substituting another audio. A queue-wide pause SHALL pause every non-terminal
task, hold new admissions (new queue entries are created paused), and survive
process restart. Resume-all releases paused tasks; retry-failed re-queues
failed tasks with a fresh auto-retry budget. Task-level auto-retry SHALL
re-queue only transient network failures (max 3, 10/20/40 s) and SHALL be
suppressed while the queue is paused.

**Amendment 2026-12-07 (user-feedback fix round).** When a play page exposes
no resolution menu, a single distinct Kwik link SHALL resolve at the feed
release's audio (the episode's only offer). Several distinct unlabeled Kwik
links SHALL fail with AudioUnavailable rather than downloading an arbitrary
link under the requested audio's label (reported: DUB requested, SUB
downloaded). The watchlist check SHALL inherit audio from AppConfig at check
time (per the 2026-12-01 §6.8 amendment) and queue that audio's release when
the episode offers it.

**Amendment 2026-11-11 (v1.1.2 fix round).** Dedupe SHALL be stable across
AnimePahe session-ID rotation: the library identity is the sanitized series
title plus episode, audio and edition, not the rotating `animeSessionId`.
Enqueue SHALL reuse a completed task for that library identity, or register a
completed task pointing at an existing `Download/PaheBatcher/<series>/` file
found through MediaStore, and SHALL NOT download the episode again. Publishing
SHALL never delete or replace an existing episode owned by another task:
MediaStore `TITLE` carries the task ID, and a non-owner publish returns the
existing URI; on older storage an existing episode is reused rather than
overwritten. A failed task from an older session SHALL be
retargeted at the fresh release instead of creating a second downloader.

#### 6.6 Segment Store & Recovery

| ID     | Requirement                                                                                         |
| :----- | :-------------------------------------------------------------------------------------------------- |
| FR-6.1 | Segments SHALL be written to `<task>/seg_XXXXXX.ts.tmp` then atomically renamed to `seg_XXXXXX.ts`. |
| FR-6.2 | A `manifest.json` per task SHALL record completed segment indices, checksums, and state.            |
| FR-6.3 | On resume, the engine SHALL download only segments not marked `done` with a matching checksum.      |
| FR-6.4 | Corrupt segments (checksum mismatch) SHALL be re-downloaded.                                        |
| FR-6.5 | `keepTemp` SHALL control whether segment files are retained after successful assembly.              |

#### 6.7 Streaming Playback

| ID     | Requirement                                                                                              |
| :----- | :------------------------------------------------------------------------------------------------------- |
| FR-7.1 | Users SHALL be able to stream an episode without downloading.                                            |
| FR-7.2 | The player SHALL enumerate available audio tracks and allow switching mid-playback.                      |
| FR-7.3 | The player SHALL enumerate quality levels and allow switching.                                           |
| FR-7.4 | The player SHALL show next/previous episode controls when a queue is active.                             |
| FR-7.5 | Playback SHALL survive app backgrounding via a foreground playback service (optional but SHOULD).        |
| FR-7.6 | If the resolved stream URL expires mid-playback, the app SHALL re-resolve and seek to the last position. |

#### 6.8 Watchlist

| ID     | Requirement                                                                                         |
| :----- | :-------------------------------------------------------------------------------------------------- |
| FR-8.1 | Users SHALL be able to add an anime to the watchlist.                                               |
| FR-8.2 | The app SHALL periodically (or on launch) check for new episodes and auto-queue them if configured. |
| FR-8.3 | The watchlist SHALL remember deleted episodes and not re-download them unless explicitly requested. |
| FR-8.4 | Watchlist entries SHALL survive anime session-ID rotation via title/URL relinking.                  |

**Descope amendment 2026-10-31 (developer).** FR-8.2 and FR-8.3 were
descoped. The watchlist stayed a manual bookmark list with session-ID
relinking (FR-8.1, FR-8.4, both shipped). Rationale: episode discovery is
owned by dedicated external trackers (e.g. Anilist); an in-app
new-episode check with auto-download duplicates that role and can silently
queue more storage than the user has. Opening a watchlist entry loads the
live episode list through the same fetch path as search, so the manual
refresh path is the app itself. MediaStore export (FR-11) remains the
already-recorded README limitation: published files land in
`Download/PaheBatcher/` directly.

**Amendment 2026-12-01 (smolfiddle, owner-approved).** The 2026-10-31
descope of FR-8.2/FR-8.3 is reversed. The watchlist gains a V1 foreground
`Check now` port of the upstream CLI `watchlist check`, per
`docs/specs/watchlist_check_port.md`: per-entry downloaded-episode history
with sticky deletion skip, manual Check now (all/one), foreground auto-check
of stale opted-in entries (6 h threshold), one auto-relink attempt on a dead
entry, Reset history, and a result summary. autoDownload defaults to OFF for
all entries (no surprise back-catalogue downloads); per-entry advanced
settings are persisted but inherited from AppConfig in V1. V1 is
foreground-only — no WorkManager — because the WebView fetch transport
requires a live UI isolate. New-episode badges remain out of scope. This is
a deliberate downstream parity port, not tracker integration.

#### 6.9 Library / Sessions

| ID     | Requirement                                                             |
| :----- | :---------------------------------------------------------------------- |
| FR-9.1 | The app SHALL list all completed and in-progress download sessions.     |
| FR-9.2 | Users SHALL be able to resume, delete, or clear-cache a session.        |
| FR-9.3 | Deleting a session SHALL remove both the MP4 and any retained segments. |

#### 6.10 Notifications

| ID      | Requirement                                                                          |
| :------ | :----------------------------------------------------------------------------------- |
| FR-10.1 | The foreground service SHALL show a persistent notification with aggregate progress. |
| FR-10.2 | The notification SHALL include pause/resume/cancel actions where feasible.           |
| FR-10.3 | Completion of a task SHALL produce a separate dismissible notification.              |
| FR-10.4 | The notification icon SHALL be a monochrome silhouette of the brand logo.            |

**Amendment 2026-12-10 (smolfiddle, user-feedback round).** FR-10.3
notifications SHALL fire only for completions that occur during the current
process lifetime: restored completed tasks are seeded silently at startup
(restore runs before the completion listener subscribes) and SHALL NOT
re-notify on launch. The completion notification SHALL use one stable
notification ID (a new completion replaces the previous shade entry), a
30-second timeout, a content intent that opens the app, and a
low-importance channel so it never heads-up over the foreground app.

#### 6.11 Export

| ID      | Requirement                                                                       |
| :------ | :-------------------------------------------------------------------------------- |
| FR-11.1 | Users SHALL be able to export a completed MP4 to public `Movies/` via MediaStore. |
| FR-11.2 | Export SHALL NOT require legacy `WRITE_EXTERNAL_STORAGE` on API 29+.              |
| FR-11.3 | Export failures SHALL be reported with retry.                                     |

---

### PART 7 — NON-FUNCTIONAL REQUIREMENTS

#### 7.1 Performance

| ID      | Requirement                                                                    |
| :------ | :----------------------------------------------------------------------------- |
| NFR-1.1 | UI frame budget: 16 ms; no download/remux work on the main isolate.            |
| NFR-1.2 | Cold start to interactive: ≤ 2.5 s on mid-tier hardware.                       |
| NFR-1.3 | Segment throughput: ≥ 8 concurrent fetches per episode without UI degradation. |
| NFR-1.4 | Remux throughput: ≥ 2× realtime for a 24-minute episode on mid-tier hardware.  |

#### 7.2 Reliability

| ID      | Requirement                                                                                       |
| :------ | :------------------------------------------------------------------------------------------------ |
| NFR-2.1 | Zero data loss on process kill: every completed segment SHALL be durable.                         |
| NFR-2.2 | Network errors SHALL be retried per policy (FR-5.5); terminal errors surfaced with cause.         |
| NFR-2.3 | The app SHALL recover gracefully from malformed manifests by failing the task with a clear error. |

#### 7.3 Battery & Thermal

| ID      | Requirement                                                                             |
| :------ | :-------------------------------------------------------------------------------------- |
| NFR-3.1 | Downloads SHALL respect Doze/App Standby via foreground service.                        |
| NFR-3.2 | The app SHOULD reduce concurrency when the device is thermally throttled (best-effort). |

#### 7.4 Storage

| ID      | Requirement                                                                      |
| :------ | :------------------------------------------------------------------------------- |
| NFR-4.1 | Default download root: app-specific external files directory (no permission).    |
| NFR-4.2 | The app SHALL estimate required space before queueing and warn on insufficiency. |
| NFR-4.3 | Temporary segments SHALL be cleaned on task completion unless `keepTemp`.        |

#### 7.5 Security & Privacy

| ID      | Requirement                                                                                |
| :------ | :----------------------------------------------------------------------------------------- |
| NFR-5.1 | `cf_clearance` and `User-Agent` SHALL be stored in Android Keystore-backed secure storage. |
| NFR-5.2 | No analytics or telemetry SHALL be enabled by default.                                     |
| NFR-5.3 | Debug logs SHALL redact cookie values and auth headers.                                    |
| NFR-5.4 | WebView SHALL have JavaScript enabled only for the challenge domain; file access disabled. |

#### 7.6 Accessibility & Internationalization

| ID      | Requirement                                                            |
| :------ | :--------------------------------------------------------------------- |
| NFR-6.1 | All interactive controls SHALL have semantic labels.                   |
| NFR-6.2 | Color contrast SHALL meet WCAG AA.                                     |
| NFR-6.3 | Strings SHALL be externalized for localization; English ships in v1.0. |

#### 7.7 Compatibility

| ID      | Requirement                                                                   |
| :------ | :---------------------------------------------------------------------------- |
| NFR-7.1 | minSdk 24; targetSdk 34; compileSdk 35.                                       |
| NFR-7.2 | SHALL run on Android 14 devices with scoped storage enforced.                 |
| NFR-7.3 | SHALL support arm64-v8a and armeabi-v7a (libmpv ABI availability permitting). |

---

### PART 8 — SUBSYSTEM DESIGN DEEP DIVES

#### 8.1 Cloudflare Subsystem

**Components**

- `CloudflareRepository` — orchestrates clearance state.
- `ChallengeScreen` — `InAppWebView` host.
- `ClearanceStore` — secure persistence.
- `ManualClearanceForm` — fallback UI.

**State Machine**

```
UNINITIALIZED ──▶ CHALLENGING ──▶ CLEARED ──▶ (403) ──▶ CHALLENGING
       │              │
       └──▶ MANUAL ───┘
```

**Detection Heuristic**

```dart
bool isChallengePage(String url, String? html) {
  final challengeMarkers = [
    'cdn-cgi/challenge-platform',
    'cf-chl',
    'Just a moment',
    'Checking your browser',
  ];
  return challengeMarkers.any((m) =>
      url.contains(m) || (html?.contains(m) ?? false));
}
```

**Cookie Extraction**

```dart
Future<Clearance> extract(WebUri url) async {
  final cookies = await CookieManager.instance().getCookies(url: url);
  final cf = cookies.firstWhere((c) => c.name == 'cf_clearance');
  final ua = await evaluateUserAgent(); // navigator.userAgent
  return Clearance(value: cf.value, userAgent: ua, capturedAt: DateTime.now());
}
```

**Mandatory Guardrails**

- The `User-Agent` used in `dio` MUST equal the captured WebView UA.
- Clearance MUST be re-captured on 403, not blindly retried.
- Manual entry MUST bypass the WebView entirely.

**Amendment 2026-10-19 (approved):** Device testing showed Cloudflare rejects
Dart/dio requests with HTTP 403 even with a valid `cf_clearance` and the exact
WebView User-Agent, while Android WebView/Chrome reach the same API on the same
device (receipts in `docs/P2_EVIDENCE.md`). Site requests (search, releases,
play pages) therefore go through `WebViewFetchTransport`, a hidden WebView
`fetch()` transport sharing the challenge cookie jar. Dio remains the
transport for Kwik and non-site hosts. The User-Agent guardrail above applies
to the WebView transport's configured UA.

**Risk Note:** Cloudflare challenge pages change. The detection heuristic SHOULD be configurable and the manual fallback is the guaranteed escape hatch.

#### 8.2 HLS Download Engine

**Design Ownership:** `lm_video_download` provides the primitives; `DownloadRepository` wraps and extends it to guarantee upstream's atomic-write semantics.

**Pipeline Stages**

1. **Resolve** — obtain M3U8 URL (via Kwik), parse master → media playlist.
2. **Plan** — enumerate segments; compute expected count and total size.
3. **Fetch** — N workers pull segments, decrypt AES-128-CBC.
4. **Persist** — write `.tmp`, fsync, atomic rename, update manifest.
5. **Assemble** — concatenate/remux to MP4.
6. **Finalize** — verify output, move to library, cleanup.

**Transport Amendment (2026-10-20, approved during P3 device testing).**
Media CDNs (`vault-*.uwucdn.top`) reject Dart's TLS fingerprint with HTTP 403
even when User-Agent and Referer match a passing request. Upstream parity is
achieved with a browser TLS stack (`curl_cffi`, `impersonate="chrome120"`). In
the app, HLS playlists, AES keys and segments SHALL be fetched through the
hidden WebView (`fetch()` from the cleared Kwik origin; the CDN allows any
origin) instead of Dio. CDN requests MUST carry the Kwik page URL as
`Referer`; a site-origin referer also returns 403.

**Amendment 2026-11-03 (approved fix round).** The hidden WebView is one page
shared by site, image and media requests. A site or image navigation SHALL
drain the in-flight media wave first, and SHALL release the site turn in a
`finally` block. Every `evaluateJavascript` call SHALL be bounded by the
transport timeout. A drain wait SHALL use a fresh completer per wait; a
completed drain completer SHALL never be reused. This prevents the v1.1.0
shared-WebView hang that froze downloads and streams at the buffer boundary
and made a manual retry hang as well.

**Atomic Write Contract**

```dart
Future<void> writeSegment(File target, Uint8List bytes) async {
  final tmp = File('${target.path}.tmp');
  final raf = await tmp.open(mode: FileMode.write);
  try {
    await raf.writeFrom(bytes);
    await raf.flush();          // force to disk
  } finally {
    await raf.close();
  }
  await tmp.rename(target.path); // atomic on same filesystem
}
```

**Manifest Schema**

```json
{
  "taskId": "uuid",
  "episode": { "number": 12, "sessionId": "..." },
  "audio": "sub",
  "quality": "1080p",
  "totalSegments": 342,
  "segments": [
    { "index": 0, "state": "done", "sha256": "...", "bytes": 481203 },
    { "index": 1, "state": "done", "sha256": "...", "bytes": 479911 }
  ],
  "updatedAt": "2026-01-01T12:00:00Z"
}
```

**Resume Algorithm**

```
load manifest
for each segment index:
   if state == done AND file exists AND checksum matches:
       skip
   else:
       enqueue for download
assemble when all done
```

**AES-128 Handling**

- Key URI and IV are read from the media playlist (`#EXT-X-KEY`).
- Key is fetched once per playlist and cached for the task.
- Decryption uses CBC with PKCS7 padding removal.

#### 8.3 Foreground Service Subsystem

**Declaration (AndroidManifest.xml)**

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC"/>
<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
<uses-permission android:name="android.permission.WAKE_LOCK"/>

<service
    android:name="com.pravera.flutter_foreground_task.service.ForegroundService"
    android:foregroundServiceType="dataSync"
    android:exported="false"/>
```

**Lifecycle**

```
App start → init service
Enqueue → service.start(taskIds)
Backgrounding → service continues (notification visible)
Pause → service.pause()
Resume → service.resume()
Cancel → service.cancel(taskId)
All done → service.stop()
```

**Two-Way Messaging**

- Service → UI: progress snapshots (throttled to 1 Hz), state transitions.
- UI → Service: pause/resume/cancel commands, config updates.

**Android 15 Note:** `dataSync` has a 6-hour/24-hour cumulative cap on API 35+. Document this; downloads resume when foregrounded. Optional mitigation: `userInitiatedDataTransfer` type if the workload qualifies.

**Q3 Decision (2026-10-20):** Keep `dataSync`. `userInitiatedDataTransfer`
stays unused for v1: the queue is user-started but can run unattended for long
periods, and the team has no device evidence that the transfer-type limits
differ in practice. The 6-hour/24-hour cap is documented, resume-on-foreground
is implemented, and the decision is revisited if a soak test hits the cap.

**Amendment 2026-10-19 (approved):** The download engine runs in the main
isolate. `flutter_foreground_task` runs a keep-alive `dataSync` service that
holds a no-op `TaskHandler` and carries the aggregate notification (FR-10.1);
segment fetching happens on the main isolate which the service keeps
prioritized. Rationale: repository state, clearance secure storage and
Riverpod wiring already live in the main isolate; moving the engine into the
task isolate added plugin-registration risk with no verified benefit. Revisit
if device evidence shows the main isolate is killed while the service runs.

#### 8.4 Playback Subsystem

**Stack:** `media_kit` (libmpv), optional `omni_player` for background playback. *(Superseded — in-app playback descoped permanently 2026-10-21; see amendments below.)*

**Track Enumeration**

```dart
final tracks = player.state.tracks.audio; // List<AudioTrack>
for (final t in tracks) {
  // t.id, t.title, t.language
}
await player.setAudioTrack(tracks[index]);
```

**SUB/DUB Strategy**

- Primary: HLS manifest exposes separate audio renditions → switch via `setAudioTrack`.
- Fallback: if SUB and DUB are separate M3U8 URLs, resolve the target URL and reload the player at the current position.

**URL Expiry Handling**

- Watch for `player.stream.error`.
- On expiry error: re-run resolution, seek to last known position, resume.

**Amendment 2026-10-20 (approved during P3).** Tapping an episode row SHALL open
an action sheet with Play downloaded (only when a completed copy exists), Stream,
and Download. Play downloaded opens the MP4 in the Android app chooser, so the
user can pick an external player. **In-app `media_kit` playback is descoped
permanently (2026-10-21).** External playback is the product decision: the
user picks their preferred player. Downloaded files are shared through a
`FileProvider` authority (`<applicationId>.fileprovider`) with a read grant.
Stream resolves the episode with the configured quality and audio, then the app
starts a tokenized loopback HLS proxy. The proxy fetches the manifest, keys and
segments through the WebView transport with the stream's Referer and UA,
rewrites every playlist URI to `127.0.0.1`, and hands the local tokenized URL to
the same Android app chooser. This supersedes the earlier remote-URL note:
Android intents cannot carry custom HTTP headers, so proxying is required. The
proxy binds loopback only, uses 128-bit random path tokens, stops after 30
minutes without requests or 4 hours in total, and stops on the next stream or
app teardown. While a stream is active the app SHALL hold a `mediaPlayback`
foreground service with an ongoing notification, so Android does not freeze the
cached process and stall the WebView fetches; the service SHALL stop with the
proxy. The external player must support HLS; in-app playback is descoped
permanently (2026-10-21).

**Amendment 2026-10-20 (approved during P3, stream player).** Streaming SHALL
launch mpv (`is.xyz.mpv`) directly instead of the Android app chooser. mpv is
the only tested and supported HLS stream player; VLC and NextPlayer stall or
fail on the proxy stream. If mpv is not installed, the app SHALL report that
mpv is required and stop the proxy. Playing downloaded files keeps the Android
chooser. This narrows the earlier chooser sentence for streams only.

**Amendment 2026-12-07 (user-feedback fix round, supersedes the "mpv required" sentence
of the 2026-10-20 stream-player amendment).** Streaming SHALL launch mpv
first; only when the pinned mpv intent finds no handler SHALL it fall back
to the Android chooser for `video/*`, so devices with VLC / Next Player /
Kee Player but no mpv can stream. If neither resolves, the app SHALL report
that no player is available and stop the proxy. Rationale: mpv remains the
tested proxy player and is unreachable-by-fallback on mpv-installed
devices; mpv-absent devices previously dead-ended. Risk: non-mpv players
vary in loopback HLS handling. Downloaded-file playback keeps the chooser
(unchanged).

**Amendment 2026-11-03 (proxy backpressure).** The loopback proxy SHALL write
response bodies with `addStream` (backpressure), never a synchronous multi-MB
`add`. A synchronous `add` of a segment could block the proxy isolate while the
external player drained its socket; the isolate's timers (including the
upstream timeout) then stopped firing and playback stalled at the ~19-second
buffer boundary. The WebView transport SHALL drain media before any site/image
navigation and release its site turn in `finally`, per the 8.2 amendment.

#### 8.5 Storage Subsystem

**Directories**

```
<appExternalFiles>/pahebatcher/
├── library/            # completed MP4s
│   └── <anime>/<ep>.mp4
├── tasks/              # per-task working dirs
│   └── <taskId>/
│       ├── manifest.json
│       ├── seg_000000.ts
│       └── ...
├── cache/              # HTTP/TTL cache
└── logs/
```

**Export Path**

- Copy or move MP4 into MediaStore `Download/PaheBatcher/` via the native platform channel (superseded path/package corrected 2026-12-07; see amendment below).
- Preserve original in library unless user opts to move.

**Amendment 2026-10-20 (approved).** Completed episodes SHALL be published to
the public `Download/PaheBatcher/` folder through MediaStore on Android 10+,
with no broad storage permission. The app-private library remains the staging
area; the staged copy is removed after publishing. Android 9 and below fall back
to a direct copy with `WRITE_EXTERNAL_STORAGE`. A configured `outputDir` keeps
the app-private behaviour. Playback and delete operate on the MediaStore URI.

**Amendment 2026-10-20 (approved during P3).** Without a configured `outputDir`,
episodes SHALL be published under a per-series folder:
`Download/PaheBatcher/<sanitized series title>/E### - AUDIO.mp4`. The series
poster SHALL be published beside them as `poster.jpg`; poster failure SHALL NOT
fail the episode download. Publishing the same filename again replaces the
existing MediaStore entry.

#### 8.6 Scraping & Kwik Unpacker

**AnimePahe Flow (parity with upstream)**

1. `GET /anime?q=<query>` → parse result cards.
2. `GET /anime/<session>/<slug>` → parse episode list (paginated via `?page=`).
3. `GET /play/<animeSession>/<episodeSession>` → parse `<a>` with `data-src`/`href` to Kwik.
4. `GET <kwik-url>` → extract eval-packed JS.
5. Unpack JS (port of the Dean Edwards p.a.c.k.e.r. algorithm) → extract `source`/`m3u8` URL.

**Referer Amendment (2026-10-20, approved during P3 device testing).**
Kwik answers HTTP 403 `Attention Required! | Cloudflare` when the request has
no AnimePahe referer. The WebView load of a Kwik page SHALL send
`Referer: https://animepahe.pw/`; UA is not the discriminator. The episode
feed may list a single audio, while the play page exposes one Kwik link set
per `data-audio`; the download dialog SHALL offer every audio the play page
publishes for that episode.

**HTML Parsing:** `package:html` with defensive selectors; log raw HTML on parse failure for diagnosis.

**Host Rotation:** Support `.pw`, `.com`, `.org`; probe on failure.

#### 8.7 Config Subsystem

```dart
class AppConfig {
  final String quality;         // "1080p"
  final AudioVariant audio;     // sub|dub
  final int maxParallel;        // default 2
  final int hlsWorkers;         // default 8
  final String outputDir;
  final bool keepTemp;
  final int resolveAhead;       // default 3
  final Duration cacheTtl;      // default 15m
  final bool autoRetry;
  final Duration clearanceTtl;  // default 24h
  final String? manualCookie;
  final String? manualUserAgent;
}
```

Persistence: JSON in `documents/config.json`, schema-versioned, migration hooks.

#### 8.8 Watchlist Subsystem

**Data Model**

```dart
class WatchlistEntry {
  final String animeSessionId;
  final String title;
  final Uri pageUrl;
  final Set<int> knownEpisodes;
  final Set<int> downloadedEpisodes;
  final Set<int> deletedEpisodes;
  final bool autoDownload;
  final DateTime lastChecked;
}
```

**Reconciliation:** on app launch and on user pull-to-refresh, fetch episode list, diff against `knownEpisodes`, add new, queue downloads if `autoDownload`. Deleted episodes are tracked separately to prevent re-download loops.

**Implementation note (2026-10-21, approved manual slice):** the current
build implements manual watchlist only. A saved entry stores the anime
snapshot (session id, title, page URL, poster, year, type, episode count)
and an `addedAt` timestamp in `documents/watchlist.json`. Entries are
deduplicated by normalized title. Users add or remove a series by long-pressing
a search result or tapping the bookmark button on the anime detail screen.
New-episode reconciliation, the known/downloaded/deleted episode sets,
auto-download, and session-ID relinking remain Phase 5 work.

**Status amendment 2026-10-31 (developer).** Session-ID relinking shipped
in P5 (title search, exact normalized-title match). Reconciliation, the
known/downloaded/deleted episode sets, and auto-download were descoped per
the Part 6.8 amendment of the same date; the reconciliation design and data
model above were retained as reference only.

**Status amendment 2026-12-01 (smolfiddle).** The 2026-10-31 descope is
reversed (see Part 6.8). V1 implements the foreground `watchlist check` port
with a v2 watchlist envelope, a pure planning function, per-entry history,
and manual/foreground triggers per `docs/specs/watchlist_check_port.md`.
Entries carry `WatchlistCheckSettings` and `downloadedEpisodeNumbers`;
history is episode-number based and sticky across folder deletion. The
reconciliation design above is superseded by the port spec.

---

### PART 9 — PRESENTATION LAYER

#### 9.1 Navigation Model

Bottom navigation (4 tabs):

1. **Search**
2. **Downloads**
3. **Watchlist**
4. **Settings**

Push routes: Anime Detail, Player, Session Detail, Onboarding, Challenge, Manual Clearance.

#### 9.2 Screen Specifications

| Screen           | Key Elements                                                                 | States                             |
| :--------------- | :--------------------------------------------------------------------------- | :--------------------------------- |
| **Search**       | Search bar, result grid (poster, title, meta)                                | idle, loading, empty, error        |
| **Anime Detail** | Hero poster, synopsis, episode list, SUB/DUB chip, "Download All" CTA        | loading, populated, empty          |
| **Downloads**    | Series-grouped task cards with progress bars, per-task actions (pause/resume/cancel) | empty, active, mixed               |
| **Player**       | Video surface, track selector, quality selector, next/prev                   | loading, playing, buffering, error |
| **Watchlist**    | List of tracked anime with last-checked and new-episode badges               | empty, populated                   |
| **Settings**     | Config form, manual clearance section, debug log viewer                      | —                                  |
| **Onboarding**   | 3-step explainer + disclaimer                                                | —                                  |
| **Challenge**    | Full-screen WebView + explanatory header                                     | —                                  |

**Amendment 2026-11-03 (approved fix round).** The Downloads screen SHALL
show an aggregate progress header and queue actions (Pause all, Resume all,
Retry failed). The local series page SHALL offer the same scoped actions, plus
per-episode pause/resume/retry/cancel, a progress bar, and the raw failure
message. Queue actions SHALL never remove completed files without the existing
confirmation.

**Amendment 2026-11-11 (v1.1.2 fix round).** The Search screen SHALL show the
eight most recent successful search terms when idle, newest first, with
individual removal and Clear all; terms are persisted across restarts. The
Anime Detail screen SHALL expose "Download all (SUB/DUB)" and "Download
range" as visible primary buttons; the old three-dot batch menu SHALL be
removed. Opening the Anime
Detail screen or a local series page SHALL automatically re-queue that
series' failed episodes once, unless the queue is manually paused; the
repository's per-task auto-retry remains the in-page retry path.

**Amendment 2026-12-07 (user-feedback fix round).** When a series offers
more than one audio, the Anime Detail header audio chips SHALL be
selectable. The per-series choice defaults to the configured audio, is not
persisted to Settings, and SHALL drive Download all, the Range dialog's
preselected audio, the multi-select queue, the single-episode download
dialog's preselection, and Stream. The system navigation bar SHALL be
painted with the in-app NavigationBar color with contrast enforcement off
(Android 12 rendered it black; reported on Moto Edge S).

#### 9.3 Branding

- **Launcher icon:** `flutter_launcher_icons` from `colored_logo.svg` → PNG densities (mdpi–xxxhdpi), plus adaptive icon (foreground + background).
- **Splash:** `flutter_native_splash` with centered colored logo on themed background.
- **In-app:** `flutter_svg` renders the logo in the Search app bar (compact) and Settings/About (full).
- **Notification icon:** monochrome silhouette derived from the logo (24dp, white).
- **Empty states:** muted logo + copy.

#### 9.4 State Management

- **Riverpod** for provider-based DI and reactive state.
- Providers (2026-12-07 inventory): `configControllerProvider`, `clearanceGateProvider`/`clearanceValidProvider`, `searchControllerProvider`, `recentSearchesProvider`, `animeDetailControllerProvider`, `downloadRepositoryProvider`/`downloadsProvider`/`downloadTaskIndexProvider`, `watchlistControllerProvider`/`watchlistCheckServiceProvider`, `streamSessionProvider`/`activeStreamProvider`, `posterLoaderProvider`/`localPosterResolverProvider`. There is no player provider (external-player descope).
- Download progress via `StreamProvider` fed from the service port.

#### 9.5 Error & Empty State Copy

Each screen defines: a title, a one-line cause, and a primary action. Example:

> **Could not load episodes.** The site is asking for a browser check. **[Solve check]** · **[Enter cookie manually]**

---

### PART 10 — ANDROID PLATFORM CONFIGURATION

#### 10.1 Manifest Summary

Actual shipped manifest (corrected 2026-12-07; earlier draft listed
permissions the app does not declare — no ACCESS_NETWORK_STATE, no
REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, no explicit usesCleartextTraffic):

```xml
<manifest ...>
  <uses-permission android:name="android.permission.INTERNET"/>
  <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
  <uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC"/>
  <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>
  <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
  <uses-permission android:name="android.permission.WAKE_LOCK"/>
  <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE"
      android:maxSdkVersion="28"/>

  <application android:label="pahebatcher" android:name="${applicationName}"
      android:icon="@mipmap/ic_launcher">

    <service
        android:name="com.pravera.flutter_foreground_task.service.ForegroundService"
        android:foregroundServiceType="dataSync"
        android:exported="false"/>

    <service
        android:name=".StreamService"
        android:foregroundServiceType="mediaPlayback"
        android:exported="false"/>

    <provider
        android:name="androidx.core.content.FileProvider"
        android:authorities="${applicationId}.fileprovider"
        android:exported="false"
        android:grantUriPermissions="true">
      <meta-data
          android:name="android.support.FILE_PROVIDER_PATHS"
          android:resource="@xml/file_paths"/>
    </provider>
  </application>
</manifest>
```

#### 10.2 Storage Access

- **Primary:** `getExternalStorageDirectory()/pahebatcher/` (no permission).
- **Export:** native MediaStore via the `pahebatcher/player` platform channel (`MainActivity`) → `Download/PaheBatcher/<series>/`, owner-tagged by task ID in MediaStore TITLE.
- **No** `MANAGE_EXTERNAL_STORAGE` (avoid Play policy friction).

#### 10.3 Notification Permissions

- Request `POST_NOTIFICATIONS` at runtime on API 33+.
- Foreground service starts regardless (notification is mandatory but visibility may vary).

#### 10.4 Build Configuration

| Setting             | Value                                           |
| :------------------ | :---------------------------------------------- |
| `minSdkVersion`     | 24                                              |
| `targetSdkVersion`  | 34                                              |
| `compileSdkVersion` | 35                                              |
| `ndk`               | `flutter.ndkVersion` (floats with the local Flutter SDK) |
| ABIs                | `arm64-v8a` (CI/release builds; armeabi-v7a not built) |

---

### PART 11 — ERROR HANDLING & RESILIENCE

#### 11.1 Error Taxonomy

| Class             | Example              | Handling                                       |
| :---------------- | :------------------- | :--------------------------------------------- |
| `NetworkError`    | timeout, DNS         | Retry with backoff; surface after max attempts |
| `ChallengeError`  | 403 / challenge page | Trigger clearance flow                         |
| `ParseError`      | selector mismatch    | Fail task; log HTML snippet                    |
| `ExtractionError` | Kwik unpack failure  | Retry resolution; fallback host                |
| `StorageError`    | disk full, IO        | Abort task; free space guidance                |
| `PlayerError`     | codec/URL expiry     | Re-resolve or surface                          |

#### 11.2 Retry Policy

```
attempts: 5
backoff: 1s, 2s, 4s, 8s, 16s (cap 30s)
jitter: ±20%
on 4xx (except 403/429): no retry
on 429: honor Retry-After
on 403: trigger clearance, single retry
```

**Amendment 2026-11-03 (approved fix round).** Task-level auto-retry: after a
transient network failure, re-queue up to 3 times at 10/20/40 s. Manual resume
or retry resets the budget. Non-transient classes (challenge, parse, extraction,
storage, requested audio unavailable) stay failed for the user; retrying them
silently burns time and hides the real cause.

**Amendment 2026-11-11 (v1.1.2 fix round).** Page-level auto-recovery: when
Anime Detail or the local series page opens, failed tasks for that series
SHALL be re-queued once with a fresh budget (the page announces the retry).
This is suppressed while the queue-wide pause is active and does not loop
while the page remains open. If the retry fails, the per-task policy above
still owns the in-page attempts; the manual Retry action remains available.

#### 11.3 Circuit Breakers

- **Cloudflare:** 3 consecutive clearance failures → stop automated attempts, present manual path.
- **Kwik:** 3 consecutive resolution failures for an episode → mark episode failed with cause.
- **Network:** global offline detection pauses queue; resumes on connectivity.

---

### PART 12 — OBSERVABILITY

| Signal                                     | Destination                   | Retention |
| :----------------------------------------- | :---------------------------- | :-------- |
| App logs (info/error)                      | Rotating file (7 days)        | 7 days    |
| Service logs                               | Same                          | 7 days    |
| Task metrics (segments, retries, duration) | Local JSON                    | 30 days   |
| Crash reports                              | Opt-in only (none by default) | —         |

**Debug Console:** Settings → "Diagnostics" exposes log viewer, config dump (redacted), and a "copy debug bundle" action.

---

### PART 13 — SECURITY & PRIVACY

- Clearance cookie and UA stored in `flutter_secure_storage` (Keystore-backed).
- No PII leaves the device except requests to AnimePahe/Kwik.
- No third-party analytics SDKs.
- WebView hardened: no file access, no universal access from file URLs, JS only for challenge flow.
- TLS only; cleartext disabled.

---

### PART 14 — TESTING STRATEGY

#### 14.1 Layers

| Layer        | Tooling                  | Coverage Goal                     |
| :----------- | :----------------------- | :-------------------------------- |
| Domain       | `test` (pure Dart)       | 90% (target)                      |
| Repositories | `test` (hand fakes)      | 80% (target)                      |
| Widget       | `flutter_test`           | Key screens                       |
| Integration  | —                        | Not implemented (descoped with P4, 2026-10-21) |
| Device       | Real Android 14 hardware | Smoke + soak                      |

*Reality note (2026-12-07): the shipped suite is unit + widget tests
(194+ passing, zero-issue `flutter analyze` gated in CI). The percentage
goals above are targets, not measured/gated coverage — no coverage tooling
runs in CI. `integration_test/` does not exist.*

#### 14.2 Critical Test Cases

| ID   | Scenario                                                           |
| :--- | :----------------------------------------------------------------- |
| T-1  | Kill process mid-download → resume downloads only missing segments |
| T-2  | Corrupt segment → checksum mismatch → re-download                  |
| T-3  | 403 → challenge → cookie captured → retried request succeeds       |
| T-4  | Manual cookie entry bypasses WebView                               |
| T-5  | UA mismatch causes failure (negative test proving the guard)       |
| T-6  | AES-128 decryption matches known vector                            |
| T-7  | Remux produces playable MP4 (ffprobe validation)                   |
| T-8  | Audio track switch mid-playback                                    |
| T-9  | Stream URL expiry → re-resolve and continue                        |
| T-10 | Foreground service survives 30-min backgrounding                   |
| T-11 | Export to MediaStore visible in Gallery                            |
| T-12 | Config migration from v0 → v1                                      |

**T-10 waiver (2026-10-21, developer).** T-10 is waived for this build. The
AI-assisted test cycle has already rebuilt, installed, and exercised the
foreground-service lifecycle repeatedly on the TECNO KL6, including service
start/stop, the foreground notification and service record, and the
stream-keep-alive path. The developer judges that one additional passive
30-minute soak adds little confidence for this personal build. OEM background
kills remain outside the app's control, so the residual risk is accepted and
documented rather than treated as proven.

**P3 acceptance amendment (2026-10-21, developer).** The separate human
acceptance gate for P3 is amended for this build. The developer's own device
runs on the TECNO KL6, together with the evidence documents, are the acceptance
record; no independent human QA pass is required.

---

### PART 15 — BUILD, RELEASE, DISTRIBUTION

| Item         | Decision                                                                |
| :----------- | :---------------------------------------------------------------------- |
| Flavors      | None — single flavor (`dev`/`prod` split not implemented)               |
| Signing      | Human gate: `key.properties` supplied locally at release time, never committed. Absent files fall back to debug signing **with a loud Gradle warning** (2026-12-07). CI builds are debug-signed compile checks. |
| CI           | GitHub Actions (SHA-pinned actions): analyze → test → debug APK + release-APK compile check |
| Versioning   | Semantic `MAJOR.MINOR.PATCH+BUILD`                                      |
| Distribution | Direct APK (GitHub releases); F-Droid-compatible (no proprietary blobs) |
| Play Store   | **Deferred** — content-policy risk given third-party media              |

---

### PART 16 — RISK REGISTER

| ID  | Risk                                        | Likelihood | Impact   | Mitigation                                                                | Owner   |
| :-- | :------------------------------------------ | :--------- | :------- | :------------------------------------------------------------------------ | :------ |
| R1  | `lm_video_download` lacks true atomic write | Medium     | High     | Fork storage layer; implement contract in §8.2                            | Eng     |
| R2  | Cloudflare blocks WebView solver            | High       | Critical | Manual cookie fallback (mandatory); UA binding                            | Eng     |
| R3  | Android 15 `dataSync` 6h cap                | Medium     | Medium   | Document; auto-resume on foreground; evaluate `userInitiatedDataTransfer` | Eng     |
| R4  | ~~`media_kit` HLS track-switch bugs~~ **Retired 2026-10-21**    | —          | —        | Descoped: external player is permanent                                     | —       |
| R5  | libmpv ABI gaps on older devices            | Low        | Medium   | Restrict to arm64 if needed                                               | Eng     |
| R6  | AnimePahe DOM changes break scraping        | High       | High     | Defensive parsing; remote-configurable selectors                          | Eng     |
| R7  | Legal/policy exposure                       | Medium     | High     | Disclaimer; no bundled content; direct distribution                       | Product |
| R8  | Kwik JS packer changes                      | Medium     | High     | Ported unpacker + tests against known vectors; fallback host rotation     | Eng     |

---

### PART 17 — DECISION LOG (ADR SUMMARY)

| ADR    | Decision                                        | Rationale                                                 |
| :----- | :---------------------------------------------- | :-------------------------------------------------------- |
| ADR-01 | Use `lm_video_download` as HLS foundation       | Matches upstream feature set; pure Dart; remux in isolate |
| ADR-02 | `flutter_inappwebview` over `cloudflare_bypass` | Mature; native CookieManager; full control                |
| ADR-03 | `flutter_foreground_task` with `dataSync`       | Explicit Android 14 compliance; two-way messaging         |
| ADR-04 | `media_kit` for playback                        | libmpv parity with upstream MPV; track switching          |
| ADR-05 | App sandbox primary storage + MediaStore export | Avoids permissions and Play policy friction               |
| ADR-06 | Riverpod for state                              | Testable, compile-safe DI                                 |
| ADR-07 | Manual clearance fallback is mandatory          | Upstream documents it; guarantees operability             |
| ADR-08 | No analytics by default                         | Privacy; reduces attack surface                           |

---

### PART 18 — ROADMAP & MILESTONES

| Phase                         | Weeks | Deliverable                                                      | Exit Criteria                                   |
| :---------------------------- | :---- | :--------------------------------------------------------------- | :---------------------------------------------- |
| **P0 — Spike**                | 1–2   | Verify `lm_video_download` atomic writes; Cloudflare WebView PoC | Both risks R1/R2 resolved with evidence         |
| **P1 — Foundation**           | 3–4   | Project skeleton, branding, config, navigation                   | App runs; logo/splash correct; settings persist |
| **P2 — Scraping & Clearance** | 5–6   | `AnimePaheRepository`, `CloudflareRepository`, challenge flow    | Search + episode listing work end-to-end        |
| **P3 — Download Engine**      | 7–8   | `DownloadRepository`, foreground service, manifest/resume        | T-1, T-2 pass; T-10 waived (2026-10-21)         |
| **P3.5 — Utility Slices**     | —     | Manual watchlist; downloads grouped by series                    | Device-verified; full suite green               |
| **P3.6 — Download Reliability** | —   | Scheduler, run tokens, dedupe, serialized persistence, transport fixes | D-01..D-18 fixed or deferred; device-verified |
| **P5 — Watchlist & Library**  | 9–10  | Watchlist reconciliation, session management, export             | T-11 passes                                     |
| **P6 — Hardening**            | 11–12 | Error polish, accessibility, performance, soak tests             | All NFRs met; crash-free ≥ 99.5%                |

**P3.5 amendment 2026-10-21 (developer).** P3.5 was not in the original
roadmap. The developer added it while testing the app during P3: after using
the build, manual watchlist add/remove and Downloads grouped by series felt
right to add before playback work, so both were implemented and verified on the
TECNO KL6. P3.5 covers only those two slices. The P5 watchlist reconciliation,
new-episode checks, auto-download, deleted-episode memory, and session-ID
relinking remain P5 work. Evidence: `docs/P3_5_EVIDENCE.md`.

**P4 descoping amendment 2026-10-21 (developer).** In-app `media_kit`
playback is descoped permanently. External playback is the product decision:
mpv for HLS streams (spec 8.4 amendments) and the Android app chooser for
downloaded MP4s. Rationale: external players are more capable, user-chosen,
and avoid the APK size cost of libmpv native libs (~20-30MB per ABI). FR-7.2
(audio track switching) and FR-7.3 (quality switching) are satisfied by the
external player's own controls. FR-7.6 (URL expiry re-resolve) is handled by
the loopback proxy's re-resolve path. T-8 and T-9 are removed from the exit
criteria. Risk R4 (media_kit HLS track-switch bugs) is retired.

**P3.6 amendment 2026-10-21 (developer).** P3.6 covers the download
reliability fix round driven by `docs/specs/spec_download_reliability_handoff.md` and
`docs/AUDIT_SWARM_2026-10-21.md`. Deliverables: `RunToken` generation
fencing, coalesced scheduler with refill, content-key dedupe with
`EnqueueOutcome`, serialized persistence (registry writer queue, manifest
chain), playlist fingerprint, single retry owner, 403 scope fix, WebView
reset cascade fix, assembly memory reduction. Evidence:
`docs/DOWNLOAD_RELIABILITY_EVIDENCE.md`.

**P5 status amendment 2026-10-31 (developer).** P5 closes with session-ID
relinking and the local series page shipped. Watchlist reconciliation,
auto-download, and deleted-episode memory (FR-8.2, FR-8.3) are descoped —
see the Part 6.8 amendment of the same date. MediaStore export (FR-11)
remains the recorded README limitation. The next planned increment is the
P6.5 hardening round on the deferred defect register (D-05, D-16, N15–N17,
N18, N19, N33) followed by the signing-identity decision for v1.1.0.

---

### PART 19 — APPENDICES

#### A. Dependency Manifest

| Package                   | Version | Purpose            |
| :------------------------ | :------ | :----------------- |
| `flutter`                 | 3.41.7 (pinned) | Framework          |
| `dio`                     | ^5.x    | HTTP               |
| `html`                    | ^0.15.x | HTML parsing       |
| `lm_video_download`       | ^1.0.0  | HLS engine         |
| `flutter_foreground_task` | ^10.0.0 | Background service |
| `flutter_inappwebview`    | ^6.x    | WebView + cookies  |
| `flutter_secure_storage`  | ^11.x   | Clearance storage  |
| `flutter_riverpod`        | ^2.x    | State              |
| `flutter_svg`             | ^2.x    | Logo               |
| `flutter_launcher_icons`  | ^0.13.x | Icons              |
| `flutter_native_splash`   | ^2.x    | Splash             |
| `uuid`                    | ^4.x    | Task IDs           |
| `crypto`                  | ^3.x    | SHA-256            |
| `path_provider`           | ^2.x    | Directories        |

*Removed from the shipped dependency set (descope amendments, corrected
2026-12-07): `media_kit`/`media_kit_video` (external-player product
decision), `flutter_media_store` (native platform channel instead),
`connectivity_plus` (not used).*`

#### B. Python → Dart Module Mapping

| Python               | Dart Equivalent                                  |
| :------------------- | :----------------------------------------------- |
| `main.py`            | Navigation + `AppBootstrap`                      |
| `downloader.py`      | `DownloadRepository` + `DownloadService`         |
| `solver.py`          | `CloudflareRepository`                           |
| `extract/scanner.py` | `AnimePaheRepository`                            |
| `extract/kwik.py`    | `KwikExtractor`                                  |
| `extract/m3u8.py`    | `HlsParser` (inside `lm_video_download` wrapper) |
| `store.py`           | `SegmentStore`                                   |
| `stream.py`          | `PlaybackService`                                |
| `config_manager.py`  | `ConfigRepository`                               |
| `watchlist.py`       | `WatchlistRepository`                            |
| `sessions.py`        | `SessionRepository`                              |
| `cache.py`           | `TtlCache`                                       |
| `http.py`            | `HttpClient` (dio wrapper)                       |
| `ui/*`               | Flutter screens                                  |

#### C. Interface Contracts (Owned by Us)

```dart
abstract class AnimePaheRepository {
  Future<List<Anime>> search(String query, {CancelToken? cancel});
  Future<AnimeDetail> fetchAnime(String sessionId);
  Future<StreamInfo> resolveStream(Episode ep, AudioVariant audio);
}

abstract class DownloadRepository {
  Future<DownloadTask> enqueue(Episode ep, AudioVariant audio, {String? quality});
  Stream<DownloadTask> watchTask(String taskId);
  Future<void> pause(String taskId);
  Future<void> resume(String taskId);
  Future<void> cancel(String taskId);
}

abstract class CloudflareRepository {
  Future<Clearance> ensureClearance({bool force = false});
  Future<void> setManual(String cookie, String userAgent);
  bool get hasValidClearance;
}
```

#### D. Glossary

See §1.4.

#### E. Open Questions

| ID  | Question                                                         | Resolution Owner | Deadline |
| :-- | :--------------------------------------------------------------- | :--------------- | :------- |
| Q1  | Does `lm_video_download` expose per-segment write hooks?         | Eng              | P0       |
| Q2  | Does AnimePahe expose DUB as a separate M3U8 or a rendition?     | Eng              | P2       |
| Q3  | Is `userInitiatedDataTransfer` appropriate for long downloads?   | Eng              | P3       |
| Q4  | Does libmpv ship armeabi-v7a for the target `media_kit` version? | Eng              | P1       |

---

### CLOSING STATEMENT

This specification is complete and implementation-ready. It preserves the upstream tool's defining guarantees — **atomic segment durability, prefetch concurrency, and track-switching playback** — while replacing desktop infrastructure with validated Android-native equivalents. The two highest risks (`lm_video_download` atomicity and Cloudflare clearance) are front-loaded into Phase 0 with explicit exit criteria, and every requirement is traceable to a test.

**Status 2026-12-01:** Phases 0–6.5 are implemented and device-verified; v1.2.0 is released. The 2026-12-01 amendment round added owner-safe deletes, proxy re-resolve, the startup clearance gate, local posters, and the foreground watchlist check port. Remaining open loops are recorded in `docs/V1_2_0_FIX_EVIDENCE.md` and the README. Next action: device-verify the new flows and close those loops.
