# Phase 3 Evidence

Date: 2026-10-20
Spec: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended — see below)
Stage: P3 download engine, foreground service, downloads UI.
Exit criteria: T-1, T-2, T-10 pass.

## What was built

- `DefaultDownloadRepository`: enqueue, resolve-ahead prefetch, pause/resume,
  cancel, delete, restore after restart. Atomic per-segment writes through
  `SegmentStore`, manifest reconciliation, remux in an isolate, output to
  `<appExternalFiles>/pahebatcher/<anime>/E### - SUB|DUB.mp4`.
- `HlsEngine`: master/media playlist parse, AES-128-CBC decrypt, bounded
  workers, segment fetch through `PaheHttpClient`.
- Foreground keep-alive service (`flutter_foreground_task`, `dataSync`) with
  aggregate notification (spec 8.3 amendment).
- Downloads tab: live progress, pause/resume/retry/cancel, per-task delete,
  multi-select batch delete with confirmation.
- Anime detail: long-press multi-select batch download, range dialog,
  config-audio download-all. Per-episode audio dialog offers every audio the
  play page publishes.
- External player chooser: tapping a completed episode (detail row or Downloads
  tile) opens the MP4 in the Android app chooser. In-app playback stays Phase 4.
- Spec amendments inserted: 8.2 Transport (2026-10-20), 8.4 external player
  chooser (2026-10-20), 8.6 Referer (2026-10-20).

## Transport receipts

Kwik requires an AnimePahe `Referer`; media CDN rejects Dart TLS. Details and
raw host probes are recorded in the spec amendments (8.2, 8.6). App behaviour:
hidden WebView sends `Referer: https://animepahe.pw/` on Kwik loads; playlists,
keys and segments are fetched through the WebView with the Kwik page as
`Referer` and `credentials: 'omit'`.

## Command receipts

`flutter analyze`: No issues found! (final run after the player feature).

```
Analyzing flutter_pahebatcher...
No issues found! (ran in 8.3s)
```

`flutter test --concurrency=1`: 87 tests, all passed. Full log at
`docs/evidence/p3/test.txt`.

Debug APK SHA-256: `451bada5f140ff0caf0d72fd8390df68fa31b57479de0da8e041cc8961db44cd`.

## Device run (physical)

Environment: TECNO KL6, Android 14, arm64, serial `13283374B9002890`, debug
APK installed over the previous build.

| File | Shows |
| :--- | :--- |
| `01-download-completed.png` | Downloads tab: Tanya E12 (DUB) completed, 145/145 segments |
| `02-player-chooser.png` | Tapping the completed episode opens the Android app chooser (Next Player, VLC, AIMP, Files by Google, Video Player, …) |
| `03-vlc-playback.png` | VLC playing the downloaded MP4: position 0:04, duration 23:41 |
| `04-batch-select-episodes.png` | Detail multi-select: 2 episodes checked, app-bar download action |
| `05-batch-select-downloads.png` | Downloads multi-select: 2 tasks checked, app-bar delete action |
| `06-batch-delete-confirm.png` | “Delete 2 downloads?” confirmation |
| `07-downloads-empty.png` | Empty state after batch delete |

Download receipt before cleanup:

```
-rw-rw---- 1 u0_a372 ext_data_rw 107242334 2026-10-20 15:51 E012 - DUB.mp4
```

After per-task delete and batch delete, the library directory and task registry
were empty:

```
$ adb shell "ls -l .../files/pahebatcher/'Saga of Tanya the Evil'/"
total 0
$ adb shell "run-as com.pahebatcher.pahebatcher cat files/download_tasks/tasks.json"
[]
```

Notification channel exists on device (`dumpsys notification`):

```
NotificationChannel{mId='pahebatcher_downloads', mName=Downloads, ... mImportance=2 ...}
```

## Exit criteria

| Criterion | Status | Basis |
| :--- | :--- | :--- |
| T-1 kill mid-download, resume only missing segments | Met (unit) | `download_repository_test.dart`: “resume downloads only missing or corrupt segments” |
| T-2 corrupt segment, checksum mismatch, re-download | Met (unit) | Same suite: manifest reconciliation re-queues corrupt segments |
| T-10 foreground service survives 30-min backgrounding | **Not met** | Attempt ended early: the test episode finished before the 30-minute pause window, so no survival receipt exists |
| Analyzer and tests green | Met | receipts above |
| End-to-end download, library file, player chooser | Met | screenshots and file receipt above |

## Addendum (2026-10-20): public Downloads and dark branding

- Completed episodes are published to public `Download/PaheBatcher/` through
  MediaStore on Android 10+. Device receipt:
  `/sdcard/Download/PaheBatcher/E024 - SUB.mp4`, 118,495,302 bytes, owner
  `media_rw`; app-private staging copy removed.
- Tapping the completed tile opened the app chooser and VLC played the
  `content://` URI (`org.videolan.vlc/.gui.video.VideoPlayerActivity`).
- Deleting the task removed the public file: `ls /sdcard/Download/PaheBatcher/`
  returned `total 0`, and the UI showed “No downloads yet”.
- Launcher adaptive background and launch/splash background changed to
  `#141214`; dark splash captured in `09-dark-splash.png`.
- Screenshots: `08-mediaStore-completed.png`, `09-dark-splash.png`,
  `10-content-uri-vlc.png`.

## Addendum (2026-10-20): loopback streaming and playback keep-alive

External streaming was exercised through the tokenized loopback HLS proxy.
Screenshots `11-stream-proxy-vlc.png` and `12-stream-proxy-vlc-progress.png`
show VLC connected and playing, but playback stalled at 0:22.

Root cause: after VLC moved to the foreground, Android froze the cached app
process, so the hidden WebView transport stopped serving segments.

```
$ adb shell cat /proc/7350/cgroup
5:freezer:/frozen
$ adb shell dumpsys activity processes | grep -A2 10084
State: D (disk sleep)
curProcState=15
```

Fix: `StreamService.kt` runs a `mediaPlayback` foreground service for the life
of the proxy, with an ongoing notification (`pahebatcher_stream`) and a partial
wake lock. `HlsProxyServer.onStarted` starts it and `onStopped` stops it, so
idle timeout and stream teardown also release it. Spec 8.4 records the
amendment.

Receipts after the fix (`14`, `16`):

```
$ adb shell dumpsys activity services com.pahebatcher.pahebatcher
* ServiceRecord{... com.pahebatcher.pahebatcher/.StreamService}
  isForeground=true foregroundId=7421 types=00000002
  foregroundNoti=Notification(channel=pahebatcher_stream ... category=transport)

$ adb shell cat /proc/10841/cgroup
5:freezer:/
3:cpuset:/foreground

VLC controls: 1:36 in `14-stream-fgs-vlc-controls.png`
VLC controls: 2:01 in `16-stream-fgs-progress.png`
```

The previous 0:22 stall did not recur; playback continued while VLC was the
top activity and the app was backgrounded.

Command receipts:

```
flutter analyze
No issues found! (ran in 10.7s)

flutter test --concurrency=1
+107: All tests passed!

flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (23.6MB)
```

APK SHA-256:
`a23e9a53f9a97dad561a68d219c26520de736f512ac7e5d59d3b6255e1080bb4`.

## Open loops

- T-10 pending: run a 30-minute backgrounding soak with an active or paused
  task and record the service state and notification at the end.
- The foreground service record was observed during the short run
  (`isForeground=true foregroundId=7421 types=00000002`); 30-minute survival
  remains unproven (T-10).
- Only “Saga of Tanya the Evil” was exercised end-to-end for dual-audio.
- Downloads tiles can show the poster placeholder while the poster loads or
  when a persisted task predates `posterUrl`.
- In-app playback (`media_kit`) and track switching remain Phase 4.
- `docs/evidence/p3/checksums.txt` lists the APK and screenshots.

## Addendum 2026-10-20: concurrent media fetches and mpv-only streaming

Seeking stalled because `WebViewFetchTransport` serialized every HLS request
behind one tail future and one shared completer, with a 60-second timeout and
five retries. The CLI proxy uses a worker pool (`hls_workers=8`). The transport
now allows up to eight concurrent media fetches with per-request completers,
serializes navigation, and cancels in-flight proxy fetches when the proxy
stops. The proxy keeps serving cached playlists.

mpv is the only supported stream player (spec 8.4 amendment 2026-10-20).
Streaming launches `is.xyz.mpv` directly; if mpv is missing the app reports
“Install mpv to stream” and stops the proxy. Downloaded files still use the
Android chooser. `17-stream-mpv.png` shows mpv at 12:42 with 1.00x speed.

Command receipts:

```
flutter analyze
No issues found! (ran in 13.5s)

flutter test --concurrency=1
+109: All tests passed!

flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (23.6MB)
```

APK SHA-256:
`264b808cfb010110d17ae9ded0e64bbf5c9ddc20e729ea8a36ef1bbed27b916c`.

Open loop: Android 14+ and OEM background limits can still kill the app
activity. The proxy and its WebView fetches live in the app process, so the
`mediaPlayback` service reduces but does not eliminate that risk. T-10 remains
open.

## Addendum 2026-10-21: downloads grouped by series

The Downloads tab now groups tasks by normalized series title, falls back to
the anime session id when the title is empty, and sorts episodes ascending with
SUB before DUB. Each group shows a poster, title, download count, and per-state
counts. Groups can collapse and keep that state through task updates and tab
switches. Group order uses the newest task creation time, so a running download
does not reorder the list as progress changes.

Device check on the TECNO KL6: two series were downloaded manually through the
app, with two episodes each. The tab showed `2 downloads · 2 done` per group,
correct posters and episode numbers, and tapping a header collapsed it. After a
force-stop and relaunch both groups and all four tasks returned.

Evidence: `docs/evidence/downloads-grouping/00-grouped.png`,
`01-collapsed.png`, `02-relaunch.png`, and `checksums.txt`.

Command receipts:

```
flutter analyze
No issues found! (ran in 7.3s)

flutter test --concurrency=1
+122: All tests passed!

flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (23.7MB)
```

APK SHA-256:
`69d46799bf6f953f263dbb8b2e57656d33adcce6c15be62c48b5652fbf58effd`.

The full-suite run also exposed a race in `_pump`: a re-resumed task could
remove the newer run from `_running`, letting `dispose` return while a write
was still pending. The cleanup now checks that the completed future is still
the tracked one. The failed-segment retry test passes repeatedly.
