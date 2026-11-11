# PaheBatcher Mobile

<p align="center">
  <img src="assets/logo/colored_logo.svg" alt="PaheBatcher Mobile" width="160"/>
</p>

<p align="center">
  <strong>Batch anime downloader for Android.</strong><br/>
  Search, queue a season, pause the queue, and stream with mpv.
</p>

<p align="center">
  <a href="https://github.com/smolfiddle/pahebatcher_mobile/releases/latest">Latest release</a>
  ·
  <a href="spec_flutter_pahebatcher.md">Specification</a>
  ·
  <a href="docs/V1_1_1_FIX_EVIDENCE.md">1.1.1 evidence</a>
</p>

---

## At a glance

| What you get | How it works |
| :--- | :--- |
| **Batch downloads** | Queue one episode, a range, or every episode; the engine resolves ahead and writes segments atomically. |
| **SUB / DUB** | The play page is authoritative. Batch picks the audio that actually exists, and fails loudly if the requested one does not. |
| **Resume** | Interrupted downloads continue from the last verified segment, never from zero. |
| **Queue control** | Pause all, resume all, retry failed; the pause survives a restart. |
| **No accidental re-downloads** | Dedupe follows the series, not AnimePahe's rotating session ID, and checks the public Downloads folder before starting. |
| **Streaming** | Tokenized loopback HLS proxy → mpv. The proxy applies backpressure so a slow player cannot freeze it. |

Current development build: **1.1.2**. Last public release: **1.1.1**
([GitHub release](https://github.com/smolfiddle/pahebatcher_mobile/releases/tag/v1.1.1)).

---

## Screenshots

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/01-downloads.png" alt="Downloads tab" width="230"/><br/>
      <sub><b>Downloads</b> — queue state, aggregate progress, series groups</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/02-series.png" alt="Local series page" width="230"/><br/>
      <sub><b>Local series</b> — every episode, progress, pause/retry/cancel</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/03-detail-actions.png" alt="Series detail with visible batch buttons" width="230"/><br/>
      <sub><b>Series detail</b> — visible Download all / Range buttons</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/04-recent-searches.png" alt="Search and recent searches" width="230"/><br/>
      <sub><b>Search</b> — recent searches, removals and Clear all</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/05-settings.png" alt="Settings" width="230"/><br/>
      <sub><b>Settings</b> — quality, audio, workers, retries, cache</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/06-streaming.png" alt="mpv streaming" width="230"/><br/>
      <sub><b>Streaming</b> — mpv through the loopback proxy</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/07-watchlist.png" alt="Watchlist" width="230"/><br/>
      <sub><b>Watchlist</b> — bookmarks and session relinking</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/08-auto-retry.png" alt="Failed episode retrying automatically" width="230"/><br/>
      <sub><b>Auto-retry</b> — opening a series re-queues its failed episodes</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/09-dedupe.png" alt="Download all skips completed episodes" width="230"/><br/>
      <sub><b>Dedupe</b> — “1 queued · 5 already present” instead of re-downloading</sub>
    </td>
  </tr>
</table>

---

## What is new in 1.1.2

- **No duplicate episodes after a session rotation.** A completed episode is
  identified by series + episode + audio + edition, not by AnimePahe's
  rotating session ID. If the public file already exists, the app registers it
  as completed instead of downloading it again.
- **No silent overwrite.** Publishing an episode now carries its task owner;
  a task will not delete or replace a file owned by another task. MediaStore
  "name (1).mp4" duplicates left by older builds are reused instead of
  multiplied.
- **Failed episodes retry themselves.** Opening a search-series detail page or
  a local series page re-queues that series' failed episodes once, with a
  visible notice. The existing per-task retry policy still runs while the page
  stays open; a manual queue-wide pause is respected.
- **Batch actions are visible.** The detail page now has real
  **Download all (SUB/DUB)** and **Range** buttons; the old three-dot batch
  menu was removed so there is one clear place to act.
- **Recent searches.** The Search screen remembers the last eight successful
  queries across restarts, with per-chip removal and Clear all.
- **Better error layout.** Long challenge/error messages scroll instead of
  overflowing when the keyboard is open.

---

## Features

### Download engine

- Atomic segment writes (.tmp → rename), SHA-256 checks per segment.
- Crash-resilient resume with a playlist fingerprint guard.
- Configurable parallel episodes, per-episode segment workers, and
  resolve-ahead buffer.
- SUB/DUB selection from the play page's real availability.
- Content-key dedupe plus a library-wide identity for session rotation.
- MediaStore existence check before enqueue, so a restored registry does not
  re-download a file that is already in Download/PaheBatcher/.
- Transient network/Kwik failures auto-retry up to three times; manual Retry
  resets the budget.

### Downloads management

- Series grouping by normalized title (sessions that rotate still group
  together).
- Aggregate header with completed/active/paused/failed counts.
- Pause all / Resume all / Retry failed, persistent across restart.
- Local series page with per-episode pause, resume, retry, cancel, delete, and
  raw failure text.
- Deleted-file detector marks tasks whose public file disappeared.

### Streaming

- External mpv playback through a tokenized loopback HLS proxy.
- Backpressured segment writes and a bounded upstream timeout.
- Foreground mediaPlayback service while the external player is foreground.
- mpv is the supported HLS player; VLC and NextPlayer stall on the proxy.

### Library

- Manual watchlist with bookmark toggles and session-ID relinking.
- Persistent recent searches.
- Cloudflare WebView clearance with manual cookie fallback.

---

## Download safety model

    enqueue
      ├─ exact task exists?           → reuse (completed / failed / queued)
      ├─ same series+episode+audio?   → reuse even if animeSessionId rotated
      ├─ public file already exists?  → register completed, do not download
      └─ otherwise                    → queue one task

When a task publishes:

1. MediaStore is queried for the same episode name (including (n) copies).
2. If a file exists and is owned by **another** task, the existing URI is
   returned; nothing is deleted.
3. If the same task is retrying, it may replace its own file.
4. Posters are series-level and are replaced as a single poster.jpg.

This is the fix for the "downloads again and overwrites the old episode"
report. The library still needs a **manual delete** if you want to remove old
duplicate files created before 1.1.2; the new build will not add more.

---

## Install

### Requirements

| Requirement | Value |
| :--- | :--- |
| Flutter | 3.41+ |
| Dart | 3.11+ |
| Android | 7.0 (API 24) or newer |
| ABI | arm64-v8a (current APK) |
| Stream player | [mpv](https://play.google.com/store/apps/details?id=is.xyz.mpv) |

### Build from source

    git clone https://github.com/smolfiddle/pahebatcher_mobile.git
    cd pahebatcher_mobile
    flutter pub get

    # Debug build + official artifact name
    flutter build apk --debug --target-platform android-arm64
    tool/package_apk.sh debug arm64
    adb install -r dist/PaheBatcher-Mobile-v1.1.2-arm64-debug.apk

A release build uses the same helper:

    flutter build apk --release --target-platform android-arm64
    tool/package_apk.sh release arm64
    # dist/PaheBatcher-Mobile-v1.1.2-arm64-release.apk

The helper writes a SHA-256 sidecar next to the APK. Release signing remains a
human gate; the current project uses the existing debug signing config.

---

## Quick start

1. **Search** a title (or pick a recent search), then open the series.
2. Check the **SUB/DUB** chips; the detail page shows what the play page
   actually offers.
3. Tap **Download all (SUB)** for the season, or **Range** for selected
   episodes. Individual episodes use the download icon on each row.
4. Open **Downloads** to watch progress. Use the menu for queue-wide actions;
   tap a series for per-episode control.
5. Tap a completed episode to open it, or use **Stream** on the detail page to
   open mpv.

### Where files go

    Download/PaheBatcher/<series>/
      E001 - SUB.mp4
      E002 - SUB.mp4
      poster.jpg

Completed downloads are also visible to the system Downloads app.

---

## Architecture

    AnimePahe search / API
            │
            ▼
    Hidden WebView fetch() transport ──► Kwik unpacker
            │
            ▼
    HLS resolver (playlist, AES-128, workers)
            │
            ▼
    Atomic segment store ──► remux ──► MediaStore / app storage
            │
            └──► tokenized loopback proxy ──► mpv

Key layers:

- lib/data/http/ — Dio + WebView transport, challenge detection.
- lib/data/download/ — HLS parsing, decrypt, plan, segment engine.
- lib/data/repositories/ — AnimePahe, Cloudflare, config, downloads,
  watchlist, recent searches.
- lib/services/ — HLS proxy, external player, notifications, MediaStore
  destination.
- lib/presentation/ — Riverpod providers and screens.

---

## Development

    flutter analyze
    flutter test
    flutter test --concurrency=1   # low-memory hosts
    flutter build apk --debug --target-platform android-arm64
    tool/package_apk.sh debug arm64

The build is bounded to a single Gradle worker and a 1.25 GB heap in
android/gradle.properties; this avoids OOM on an 8 GB host when a device
build and an IDE are open. Stop daemons when switching variants:

    cd android && ./gradlew --stop

---

## Known limitations

- **External player only.** In-app playback is descoped; mpv is the supported
  HLS player.
- **Some releases still fail** with Cloudflare clearance required or
  Could not unpack Kwik page. The page auto-retry and Retry failed give them
  another run; a clearance failure still needs the in-app browser check.
- **Old duplicate files** created before 1.1.2 are not deleted automatically;
  the new build simply refuses to create more. Delete them from Downloads if
  you want the folder clean.
- **Android 15+ dataSync cap** limits foreground service runtime; queued work
  resumes when the app is foregrounded.
- **Streaming** was device-verified to a 66-second playhead on the TECNO KL6;
  a full episode/screen-off soak is still an open loop.
- **Dual-audio coverage** is verified on the test series, not the whole
  catalog.
- **Changing the download location** requires an app restart (the engine is
  built once at launch).
- **Watchlist reconciliation** is descoped: no automatic new-episode checks or
  auto-download. The watchlist is a manual bookmark list with relinking.
- **Release signing** is not configured; current APKs use debug signing.

---

## Documentation

| Document | Description |
| :--- | :--- |
| [spec_flutter_pahebatcher.md](spec_flutter_pahebatcher.md) | Source of truth, with dated amendments |
| [docs/V1_1_1_FIX_EVIDENCE.md](docs/V1_1_1_FIX_EVIDENCE.md) | 1.1.1 download/audio/stream evidence |
| [docs/V1_1_2_FIX_EVIDENCE.md](docs/V1_1_2_FIX_EVIDENCE.md) | 1.1.2 dedupe/auto-retry/search evidence |
| [docs/evidence/](docs/evidence/) | Device screenshots and raw task evidence |
| [docs/DOWNLOAD_RELIABILITY_EVIDENCE.md](docs/DOWNLOAD_RELIABILITY_EVIDENCE.md) | Reliability decisions and tests |
| [AGENTS.md](AGENTS.md) | Agent rules and stage history |

---

## License

[MIT](LICENSE) © 2026 PaheBatcher Mobile

PaheBatcher hosts no content and provides no accounts. Users are responsible
for complying with applicable laws and the terms of the services they use.
