<div align="center">

<img src="assets/logo/colored_logo.svg" alt="PaheBatcher Mobile" width="180"/>

# PaheBatcher Mobile

**Batch anime downloader for Android — stream or save, with crash-resilient resume.**

Flutter Android port of the [`pahebatcher`](https://github.com/smolfiddle/pahebatcher) CLI.

</div>

---

## Screenshots

<div align="center">
  <img src="docs/evidence/p3_5/watchlist/00-search-bookmark.png" alt="Search" width="200"/>
  <img src="docs/evidence/p2/01-anime-detail.png" alt="Anime Detail" width="200"/>
  <img src="docs/evidence/download-reliability/07-downloads-progress.png" alt="Downloads" width="200"/>
</div>

<div align="center">
  <img src="docs/evidence/p3_5/downloads-grouping/00-grouped.png" alt="Grouped Downloads" width="200"/>
  <img src="docs/evidence/p5-p6-final/01-downloads-rows.png" alt="Series View" width="200"/>
  <img src="docs/evidence/p3/03-vlc-playback.png" alt="Playback" width="200"/>
</div>

<div align="center">
  <img src="docs/evidence/p3/01-download-completed.png" alt="Download Complete" width="200"/>
  <img src="docs/evidence/p3/17-stream-mpv.png" alt="Stream in mpv" width="200"/>
  <img src="docs/evidence/p3_5/watchlist/01-watchlist-persisted.png" alt="Watchlist" width="200"/>
</div>

---

## Features

### Download Engine
- **Batch download** — queue single episodes, ranges, or entire seasons
- **Crash-resilient resume** — atomic segment writes; interrupted downloads resume from the exact segment
- **Concurrent prefetch** — stream URL resolution runs ahead of downloads for higher throughput
- **SUB/DUB selection** — series availability is read from the play page, so a batch defaults to SUB when SUB exists even if the release feed lists only DUB
- **Smart dedupe** — one task per episode + audio; completed episodes are never re-downloaded
- **Playlist fingerprint** — resume never mixes segments from different playlists
- **Task auto-retry** — transient network failures re-queue up to 3 times (10/20/40 s); manual retry resets the budget

### Downloads Management
- **Series grouping** — downloads organized by anime with poster, summary, and status
- **Local series page** — tap a series to view episodes instantly (no network fetch)
- **Series delete** — remove all downloads for a series with one tap and confirmation
- **Deleted-file detector** — tasks whose files were deleted externally are marked automatically
- **Pause / Resume / Retry / Cancel** — full control over every task
- **Queue controls** — Pause all / Resume all / Retry failed at the Downloads tab and per series; a queue-wide pause survives restart
- **Progress header** — aggregate segments, active/paused/failed counts, and per-series progress

### Streaming
- **External player** — mpv for HLS streams, Android chooser for downloaded files
- **Backpressured HLS proxy** — segment writes yield to the event loop, so a slow player socket cannot freeze the proxy and stall playback at the buffer boundary
- **Background streaming** — `mediaPlayback` foreground service keeps the process alive while the external player is foreground

### Watchlist
- **Manual bookmark** — long-press a search result or tap the bookmark on the detail screen
- **Session ID relinking** — find new sessions when AnimePahe rotates IDs (search by title)

### Cloudflare
- **WebView clearance** — in-app browser check solver with `cf_clearance` capture
- **Manual cookie fallback** — paste cookies from a desktop browser when automation fails
- **Hidden WebView transport** — site requests run through a browser engine that bypasses TLS fingerprinting

---

## Requirements

| Requirement | Value |
| :--- | :--- |
| Flutter | 3.24+ / Dart 3.5+ |
| Android SDK | compileSdk 35 |
| Android version | 7.0 (API 24) or higher |
| Architecture | arm64-v8a, armeabi-v7a |
| External player | [mpv](https://play.google.com/store/apps/details?id=is.xyz.mpv) (for HLS streaming) |

---

## Installation

### From source

```sh
# Clone the repository
git clone <repo-url>
cd flutter_pahebatcher

# Install dependencies
flutter pub get

# Build debug APK
flutter build apk --debug

# Install on connected device
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

### Release build

```sh
flutter build apk --release --target-platform android-arm64
```

---

## Usage

### 1. Search and Browse

Tap **Search** and type an anime title. Open a series to browse episodes with
SUB/DUB chips, episode count, and download status badges.

### 2. Download Episodes

| Action | How |
| :--- | :--- |
| **Single episode** | Tap the download icon on any episode row |
| **Batch download** | Tap the three-dot menu → "Download all" or "Download range" |
| **Audio selection** | A dialog appears when SUB and DUB are both available |

Downloads run in the background with a persistent notification showing
aggregate progress.

### 3. Manage Downloads

The **Downloads** tab shows an aggregate progress header and series grouped
by anime. The three-dot menu holds **Pause all**, **Resume all**, and **Retry
failed**; the trash icon deletes a series and all its files. Tap any series to
open its local episode list and the same scoped queue actions.

Each episode tile has:
- **Pause** — pause an active download
- **Resume** — resume a paused download
- **Retry** — retry a failed download
- **Cancel** — remove the queued/partial task (partial segments are discarded)
- **Delete** — remove a completed download and its file

### 4. Stream

Tap an episode → **Stream** → opens mpv with a tokenized loopback HLS proxy.
The proxy handles all AnimePahe/Kwik headers so the player needs no
configuration.

> **Note:** mpv is the only supported stream player. VLC and NextPlayer stall
> or fail on the proxy stream.

### 5. Watchlist

Long-press a search result or tap the bookmark icon on the detail screen to
add a series to your watchlist. If AnimePahe rotates the session ID, tap the
link icon on a watchlist entry to find the new session automatically.

### 6. Settings

Configure quality (360p–1080p), audio variant, parallel episodes (1–8),
segment workers (1–16), resolve-ahead buffer, auto-retry, cache TTL, and
Cloudflare clearance TTL. Manual cookie entry is available when automation
fails.

---

## How It Works

```
┌──────────────┐     ┌──────────────────┐     ┌─────────────────┐
│  AnimePahe   │────▶│ Hidden WebView   │────▶│  Kwik Unpacker  │
│  search/API  │     │ fetch() transport │     │  (JS p.a.c.k.e.r)│
└──────────────┘     └──────────────────┘     └────────┬────────┘
                                                       │ M3U8 URL
                       ┌───────────────────────────────▼────────┐
                       │            HLS Download Engine          │
                       │  Atomic segments · AES-128 · Resume     │
                       └───────────────────┬────────────────────┘
                                           │
                       ┌───────────────────▼────────────────────┐
                       │     MediaStore / App Storage            │
                       │  Download/PaheBatcher/<series>/         │
                       └────────────────────────────────────────┘
```

- **Atomic segment writes** — each segment is written to a `.tmp` file,
  flushed, then renamed. A process kill never corrupts a completed segment.
- **Checksum validation** — SHA-256 recorded per segment; corrupt segments
  are re-downloaded on resume.
- **Playlist fingerprint** — resume verifies the media playlist hasn't changed;
  drift resets the segment store to prevent mixing generations.
- **Single retry owner** — segment-level retries with exponential backoff and
  cancellable delays. `autoRetry = false` disables all retries.

---

## Tech Stack

| Component | Technology |
| :--- | :--- |
| Framework | Flutter / Dart |
| State management | Riverpod |
| HTTP / TLS | Dio + hidden WebView `fetch()` transport |
| HTML parsing | `package:html` |
| HLS parsing | `lm_video_download` (parser + AES decryptor) |
| Cloudflare | `flutter_inappwebview` + native CookieManager |
| Foreground service | `flutter_foreground_task` |
| Secure storage | `flutter_secure_storage` (Keystore) |
| MediaStore export | Method channel → MediaStore API |
| External playback | mpv (HLS) / Android chooser (MP4) |

---

## Project Structure

```
lib/
├── data/
│   ├── cache/           # TTL cache
│   ├── download/        # HLS engine (parser, decrypt, plan)
│   ├── http/            # HTTP client, WebView transport, challenge detection
│   ├── repositories/    # AnimePahe, Cloudflare, Config, Download, Watchlist
│   ├── scraping/        # AnimePahe parser, Kwik extractor
│   └── storage/         # Segment store (atomic writes), Task registry
├── domain/
│   ├── errors.dart      # Typed error taxonomy
│   └── models/          # Anime, DownloadTask, StreamInfo, WatchlistEntry
├── presentation/
│   ├── providers/       # Riverpod providers
│   ├── screens/         # Search, Detail, Downloads, Watchlist, Settings
│   └── widgets/         # Shared UI components
└── services/            # HLS proxy, external player, notifications
```

---

## Development

```sh
# Run analyzer
flutter analyze

# Run tests
flutter test --concurrency=1

# Build debug APK
flutter build apk --debug

# Run on device
flutter run -d <device-id>

# Format code
dart format .
```

---

## Known Limitations

- **In-app playback** is descoped. External player is the product decision.
- **mpv only** for HLS streams. VLC and NextPlayer stall on the proxy stream.
- **Android 15+ `dataSync` cap** — foreground service has a 6-hour/24-hour
  cumulative limit. Downloads resume when the app is foregrounded.
- **T-10 soak** was waived. Foreground-service survival across 30 minutes of
  backgrounding was not recorded as a soak test.
- **Dual-audio pages** are verified on the TECNO KL6 for the 2026-11-03 test series (play page exposed both jpn and eng); the rest of the catalog is not exhaustively verified.
- **Streaming** was verified to a 66-second playhead on the TECNO KL6; a full-episode or screen-off soak was not recorded. The TECNO freezer can park the app process while mpv is foreground; the proxy backpressure fix is what kept segments flowing in the device test.
- **Some episodes still fail** with `Cloudflare clearance required` or `Could not unpack Kwik page`. Retry failed re-queues them, and transient Kwik failures auto-retry up to three times; a clearance failure still needs the normal in-app clearance flow.
- **Duplicate posters** left by builds before 1.1.1 (`poster (n).jpg`) are cleaned on the next poster publish for that series; new publishes keep one poster.
- **Export to MediaStore** is redundant (files are in `Download/PaheBatcher/`).
  Not implemented.
- **Watchlist reconciliation** is descoped (2026-10-31): no automatic
  new-episode checks and no auto-download. Episode discovery belongs to
  external trackers; the watchlist stays a manual list with session
  relinking, and opening an entry always shows the live episode list.
- **Changing the download location** applies after an app restart (the
  engine is built once at launch; other settings apply immediately).

---

## Documentation

| Document | Description |
| :--- | :--- |
| [`spec_flutter_pahebatcher.md`](spec_flutter_pahebatcher.md) | **Source of truth** — full technical specification |
| [`docs/specs/spec_download_reliability_handoff.md`](docs/specs/spec_download_reliability_handoff.md) | Download reliability handoff spec (defect register, invariants, workstreams) |
| [`docs/AUDIT_SWARM_2026-10-21.md`](docs/AUDIT_SWARM_2026-10-21.md) | Audit swarm findings (36 new defects from codebase scan) |
| [`docs/DOWNLOAD_RELIABILITY_EVIDENCE.md`](docs/DOWNLOAD_RELIABILITY_EVIDENCE.md) | Reliability + hardening evidence (decisions, tests, device results) |

### Phase Evidence

Device testing evidence (TECNO KL6, Android 14) lives in [`docs/evidence/`](docs/evidence/).

- [`docs/P0_EVIDENCE.md`](docs/P0_EVIDENCE.md) — Spike audit
- [`docs/P1_EVIDENCE.md`](docs/P1_EVIDENCE.md) — Foundation
- [`docs/P2_EVIDENCE.md`](docs/P2_EVIDENCE.md) — Scraping & clearance
- [`docs/P3_EVIDENCE.md`](docs/P3_EVIDENCE.md) — Download engine
- [`docs/P3_5_EVIDENCE.md`](docs/P3_5_EVIDENCE.md) — Utility slices

---

## License

[MIT](LICENSE) © 2026 PaheBatcher Mobile

PaheBatcher hosts no content and provides no accounts. Users are
responsible for complying with applicable laws and terms.

---

<div align="center">
  <sub>Built with Flutter · Tested on TECNO KL6 (Android 14)</sub>
</div>
