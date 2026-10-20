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

## Open loops

- T-10 pending: run a 30-minute backgrounding soak with an active or paused
  task and record the service state and notification at the end.
- The foreground service record was not observed in `dumpsys activity services`
  during the short attempt; the notification channel exists, but service
  survival remains unproven.
- Only “Saga of Tanya the Evil” was exercised end-to-end for dual-audio.
- Downloads tiles can show the poster placeholder while the poster loads or
  when a persisted task predates `posterUrl`.
- In-app playback (`media_kit`) and track switching remain Phase 4.
- `docs/evidence/p3/checksums.txt` lists the APK and screenshots.
