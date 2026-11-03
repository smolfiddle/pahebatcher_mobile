# V1.1.1 Fix Evidence — 2026-11-03/04

Device: TECNO KL6 (Android 14), connected over adb.
Build: `1.1.1+4` (versionName 1.1.1, versionCode 4), arm64 release APK.
Base: v1.1.0 (5e5aab8) with the discarded v1.1.1 hang-fix stash applied,
then extended for audio selection, queue controls and streaming backpressure.

## Defects addressed

1. **Downloads stalled and retry appeared to do nothing.** The v1.1.0
   shared-WebView site-priority drain reused a completed `Completer`, and
   `evaluateJavascript` had no timeout. A site/image navigation could tear down
   the media page's JS context while a segment fetch was in flight, parking the
   segment worker until a 60 s timeout and making a manual retry repeat the
   hang. Fixed in `webview_fetch_transport.dart`: fresh drain completer per
   wait, drain before every site/image navigation, site turn released in
   `finally`, and every JS evaluate bounded by the transport timeout. A task-
   level auto-retry was added for transient network and Kwik-unpack failures
   (3 attempts, 10/20/40 s); manual resume/retry resets the budget.
2. **Batch downloads defaulted to DUB even when SUB existed.** The release
   feed can list only one language. The play page is authoritative. The parser
   now scopes `eng` detection to `data-audio`/class/text (a fansub name or Kwik
   slug containing "eng" no longer mislabels SUB), the detail controller probes
   one representative release per feed audio, and batch selection forces the
   requested audio only when the series-level availability confirms it. The
   resolver now fails with `AudioUnavailableException` instead of silently
   labeling the other audio.
3. **Streaming stopped at ~19 s.** The loopback proxy wrote multi-MB segment
   bodies with a synchronous `HttpResponse.add`. When the player socket was
   full, that call blocked the proxy isolate; timers (including the 20 s
   upstream timeout) stopped firing and playback stalled at the buffer
   boundary. The proxy now uses `addStream` (backpressure), has a 20 s upstream
   timeout, and logs request outcomes in debug. The shared-WebView drain fixes
   above keep the media page alive during poster/site activity.
4. **No controllable queue pause/resume and no retry-failed action.** Added
   persistent queue pause (`tasks.json` schema v2 `queuePaused`), pause-all,
   resume-all, retry-failed, scoped pause/resume/retry on the local series
   page, per-episode cancel, progress header, aggregate/per-series progress,
   and visible error text.

## Static analysis

```
$ flutter analyze
No issues found! (ran in 23.7s)
```

## Tests

```
$ flutter test
...
00:25 +159: All tests passed!
```

Added tests: parser audio-attribute precedence, exact-audio resolver failure,
audio selection matrix, queue pause persistence/restart, pause-all/resume-all,
retry-failed, quick pause/resume fencing, registry queue flag.

## Build

```
$ flutter build apk --release --target-platform android-arm64 --no-pub
✓ Built build/app/outputs/flutter-apk/app-release.apk (23.8MB)
```

A debug APK was also built and device-tested. The release APK was installed
over it (`adb install -r`) and launched on the KL6; package versionName 1.1.1,
versionCode 4.

SHA-256: see `apk.sha256` (release asset). Gradle is bounded to 1.25 GB / one
worker in `android/gradle.properties` to avoid the host OOM that killed an
earlier two-daemon build.

## Device evidence

### Upgrade and retry

Installed over the existing 1.0.1 install without clearing app data. A task
that had failed with `Cloudflare clearance required` re-queued on Retry and
completed:

```
state=completed totalSegments=156 completedSegments=156
outputPath=content://media/external_primary/downloads/1000886394
/sdcard/Download/PaheBatcher/Welcome to Demon School Iruma-kun/E001 - SUB.mp4
176M
```

This is the direct "cannot retry" receipt: the same task, same screen, same
stored partial segment store, completed after Retry.

### Queue pause / resume / retry failed

- Pause all from the Downloads menu → `queuePaused=true`, 8 paused, 3 failed,
  2 completed; the flag survived the next process launch.
- Resume all → 3 downloading, 1 resolving, 7 queued; segment counters advanced
  (E002 went 141/145 → 144/145 and completed; `E002 - SUB.mp4`, 99 MB).
- Retry failed is present in the same menu and re-queues failed tasks with a
  fresh auto-retry budget.

Screenshots: `01-downloads-paused.png`, `02-episode-actions.png`.

### Batch SUB/DUB

Opened `Trapped in a Dating Sim ... 2`, whose live release feed lists all 12
episodes as `eng` while the play page exposes both `jpn` and `eng`. Batch
"Download all (SUB)" created 12 tasks, and every task row persisted
`audio=sub`:

```
E01 audio=sub ... E12 audio=sub
```

Full task list: `04-tasks-final.json`; audio summary:
`05-tasks-batch-sub.txt`.

### Streaming

Episode 4 streamed through mpv while the loopback proxy served segments 1–12
continuously. After 35 s the MPV media session reported
`state=PLAYING position=40000`; a second check reported `position=66000`
(66 s), well past the reported 19 s stall. Screenshot:
`03-stream-66s.png`.

One earlier stream opened paused at 00:00 (mpv state PAUSED) until a media
PLAY key was sent; after that it played continuously. The fix receipt is the
66 s position plus continuous proxy segment logs, not the paused first frame.

## Rejected experiment (recorded honestly)

A native OkHttp/HttpURLConnection media path and a native loopback proxy were
built and device-tested. The CDN (`vault-*.owucdn.top`) answers HTTP 403 to
both native stacks even with UA/Referer/Origin/Sec-Fetch and fresh HTTP/1.1
connections; the browser WebView is required for this CDN. Those experiments
were removed from the shipped build. An active MediaSession was also tried in
the foreground service and made mpv open paused (audio-focus interaction), so
it was removed. The shipped fix stays on the WebView transport and fixes the
proxy backpressure that actually stalled it.

## Open loops

- Streaming was verified to 66 s on one episode, not a full 24-minute soak.
- Some episodes still fail `Cloudflare clearance required` or
  `Could not unpack Kwik page`; Retry failed retries them, and transient Kwik
  failures auto-retry three times. A clearance failure still needs the normal
  in-app clearance flow.
- The TECNO freezer keeps the app process in the `/frozen` cgroup while mpv is
  foreground; the WebView path nevertheless served segments once the
  synchronous write was removed. Long background playback across screen-off
  or OEM battery modes is not soak-tested.
- Existing duplicate `poster (n).jpg` files from older builds remain until the
  next poster publish for that series; new publishes clean `poster*` rows.
- The release APK is signed with the project's existing debug signing config,
  matching v1.0.1/v1.1.0. A production signing identity remains a human gate.
