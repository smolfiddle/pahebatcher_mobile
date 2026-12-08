# PaheBatcher Mobile

<p align="center">
  <img src="assets/logo/colored_logo.svg" alt="PaheBatcher Mobile" width="160"/>
</p>

<p align="center">
  <strong>Batch anime downloader for Android.</strong><br/>
  Search, queue a season, pause the queue, download in the background, and stream to your player.
</p>

<p align="center">
  <a href="https://github.com/smolfiddle/pahebatcher_mobile/releases/latest">Latest release</a>
  ·
  <a href="spec_flutter_pahebatcher.md">Specification</a>
  ·
  <a href="docs/V1_2_5_FIX_EVIDENCE.md">latest release evidence</a>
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
| **Streaming** | Tokenized loopback HLS proxy → your player (mpv preferred). Backpressured writes, automatic re-resolve when a CDN token expires, and a Stop control. A keep-alive service lets the proxy keep serving while the player plays fullscreen — no floating window needed. |
| **Watchlist check** | Check now re-scans saved series, queues only missing episodes, remembers deletions, and never re-downloads a file that is already present. |
| **Browser check up front** | On first launch the app offers to solve the Cloudflare check (or enter a cookie manually). Skip it and use offline features; core actions re-offer it. |
| **Posters** | Series posters are read from the downloaded `poster.jpg` beside the episodes; tap the detail-page poster to expand it. |

Download the latest APK from
[GitHub releases](https://github.com/smolfiddle/pahebatcher_mobile/releases/latest).

**Which file do I install?** Only this one:
`PaheBatcher-Mobile-vX.Y.Z-arm64.apk` (~24 MB; older releases name it
`...-arm64-release.apk`). The other files are not for installing:

- `...-arm64-debug.apk` (~96 MB) is the unoptimized developer build.
  Releases attach it as build evidence — ignore it.
- `....sha256` files are text checksums used to verify a download.
  They are not installable either.

---

## Screenshots

Downloads, detail, search and streaming shots recaptured on v1.2.5
(`docs/evidence/swarm_2026-12-07/`); the rest date from v1.1.2 and their
layouts are largely unchanged. The startup browser-check gate and watchlist
Check now controls (v1.2.0+) are not shown here.

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/evidence/swarm_2026-12-07/13-downloads-after-dubs.png" alt="Downloads tab" width="230"/><br/>
      <sub><b>Downloads</b> — queue state, aggregate progress, series groups</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/02-series.png" alt="Local series page" width="230"/><br/>
      <sub><b>Local series</b> — every episode, progress, pause/retry/cancel</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/swarm_2026-12-07/06-detail-dub-selected.png" alt="Series detail with SUB/DUB chips and visible batch buttons" width="230"/><br/>
      <sub><b>Series detail</b> — SUB/DUB chips, visible Download all / Range buttons</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/evidence/swarm_2026-12-07/04-search-results.png" alt="Search results with watchlist bookmark buttons" width="230"/><br/>
      <sub><b>Search</b> — results with bookmark buttons, recent searches</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/v1_1_2/05-settings.png" alt="Settings" width="230"/><br/>
      <sub><b>Settings</b> — quality, audio, workers, retries, cache</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/evidence/swarm_2026-12-07/30-user-streaming-now.png" alt="mpv playing fullscreen via the loopback proxy" width="230"/><br/>
      <sub><b>Streaming</b> — mpv fullscreen through the loopback proxy (no floating window)</sub>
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
- Owner-safe publishing: a task never deletes or replaces a file owned by
  another task, and legacy (n) copies are reused.
- Transient network/Kwik failures auto-retry up to three times; manual Retry
  resets the budget.

### Downloads management

- Series grouping by normalized title (sessions that rotate still group
  together).
- Aggregate header with completed/active/paused/failed counts.
- Pause all / Resume all / Retry failed, persistent across restart.
- Local series page with per-episode pause, resume, retry, cancel, delete, and
  raw failure text.
- Page-level auto-retry: opening a detail or local series page re-queues that
  series' failed episodes once, with a visible notice.
- Visible Download all (SUB/DUB) and Range buttons on the detail page.
- Deleted-file detector marks tasks whose public file disappeared.
- Long challenge/error messages scroll instead of overflowing when the keyboard
  is open.

### Streaming

- External mpv playback through a tokenized loopback HLS proxy.
- Backpressured segment writes and a bounded upstream timeout.
- Foreground mediaPlayback service while the external player is foreground.
- mpv is the preferred, tested HLS player and is tried first. When mpv is
  not installed, streaming falls back to the Android player chooser (VLC,
  Next Player, Kee Player, …); those players' proxy behavior can vary.
- Playback setup: tap **Stream** on an episode, then switch to your player —
  it can go fullscreen. The mediaPlayback keep-alive service keeps
  PaheBatcher unfrozen in the background so the proxy keeps serving segments
  for the whole episode (no floating/split window needed; device-verified on
  the TECNO KL6). Use the banner's Stop button (or the notification's) to end
  the stream.

### Library

- Manual watchlist with bookmark toggles and session-ID relinking.
- Persistent recent searches: the last eight successful queries, with
  per-chip removal and Clear all.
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
duplicate files created by older builds; the new build will not add more.

---

## Install

### Requirements

| Requirement | Value |
| :--- | :--- |
| Flutter | 3.41+ |
| Dart | 3.11+ |
| Android | 7.0 (API 24) or newer |
| ABI | arm64-v8a (current APK) |
| Stream player | [mpv](https://play.google.com/store/apps/details?id=is.xyz.mpv) (preferred; any HLS-capable player via the chooser fallback) |

### Build from source

    git clone https://github.com/smolfiddle/pahebatcher_mobile.git
    cd pahebatcher_mobile
    flutter pub get

    # Debug build + official artifact name
    flutter build apk --debug --target-platform android-arm64
    tool/package_apk.sh debug arm64
    adb install -r dist/PaheBatcher-Mobile-*-arm64-debug.apk

A release build uses the same helper:

    flutter build apk --release --target-platform android-arm64
    tool/package_apk.sh release arm64
    # dist/PaheBatcher-Mobile-*-arm64.apk

The helper writes a SHA-256 sidecar next to the APK. Release signing remains a
human gate; the current project uses the existing debug signing config.

---

## Quick start

1. **Search** a title (or pick a recent search), then open the series.
2. On the detail page, tap the **SUB/DUB** chips to pick this series' audio
   (the chips show what the play page actually offers; the choice defaults
   to your Settings audio and does not change it).
3. Tap **Download all** (it follows your chip choice — SUB or DUB) for the
   season, or **Range** for selected episodes. Individual episodes use the
   download icon on each row.
4. Open **Downloads** to watch progress. Use the menu for queue-wide actions;
   tap a series for per-episode control.
5. Tap a completed episode to open it, or use **Stream** on the detail page to
   open your player (mpv when installed, otherwise the Android chooser).
   Watch fullscreen if you like — the keep-alive service keeps PaheBatcher
   serving segments in the background, no floating window needed.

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

- **External player only.** In-app playback is descoped; mpv is the preferred
  HLS player (other players are offered via the system chooser when mpv is
  absent).
- **Some releases still fail** with Cloudflare clearance required or
  Could not unpack Kwik page. The page auto-retry and Retry failed give them
  another run; a clearance failure still needs the in-app browser check.
- **Old duplicate files** created by older builds are not deleted
  automatically; the new build simply refuses to create more. Delete them from
  Downloads if you want the folder clean.
- **Android 15+ dataSync cap** limits foreground service runtime; queued work
  resumes when the app is foregrounded.
- **Streaming** is device-verified playing fullscreen without a floating
  window on the TECNO KL6 (proxy keeps serving in the background); a
  screen-off soak is still an open loop.
- **Dual-audio coverage** is verified on the test series, not the whole
  catalog.
- **Changing the download location** requires an app restart (the engine is
  built once at launch).
- **Watchlist check is foreground-only**: no background scheduling (the WebView
  transport needs a live UI isolate). New-episode badges are not in V1.
  Auto-download defaults to off; enable it per entry for stale checks.
- **Release signing** is not configured; current APKs use debug signing.

---

## Documentation

| Document | Description |
| :--- | :--- |
| [spec_flutter_pahebatcher.md](spec_flutter_pahebatcher.md) | Source of truth, with dated amendments |
| [docs/V1_2_5_FIX_EVIDENCE.md](docs/V1_2_5_FIX_EVIDENCE.md) | Latest release (1.2.5): verification, checksums |
| [docs/SWARM_FIX_EVIDENCE_2026-12-07.md](docs/SWARM_FIX_EVIDENCE_2026-12-07.md) | 79-finding swarm audit fix round |
| [docs/FEEDBACK_FIX_EVIDENCE_2026-12-07.md](docs/FEEDBACK_FIX_EVIDENCE_2026-12-07.md) | User-feedback fix round (nav bar, icon, DUB/SUB, players) |
| [docs/V1_2_0_FIX_EVIDENCE.md](docs/V1_2_0_FIX_EVIDENCE.md) | 1.2.0: ownership, stream recovery, watchlist check and UX evidence |
| [docs/V1_1_2_FIX_EVIDENCE.md](docs/V1_1_2_FIX_EVIDENCE.md) | Dedupe, auto-retry and search evidence |
| [docs/V1_1_1_FIX_EVIDENCE.md](docs/V1_1_1_FIX_EVIDENCE.md) | 1.1.1 download/audio/stream evidence |
| [docs/specs/watchlist_check_port.md](docs/specs/watchlist_check_port.md) | Approved watchlist Check now port spec |
| [docs/evidence/](docs/evidence/) | Device screenshots and raw task evidence |
| [docs/DOWNLOAD_RELIABILITY_EVIDENCE.md](docs/DOWNLOAD_RELIABILITY_EVIDENCE.md) | Reliability decisions and tests |
| [AGENTS.md](AGENTS.md) | Agent rules and stage history |

---

## License

[MIT](LICENSE) © 2026 PaheBatcher Mobile

PaheBatcher hosts no content and provides no accounts. Users are responsible
for complying with applicable laws and the terms of the services they use.
