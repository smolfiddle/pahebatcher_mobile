# Phase 0 Evidence

Date: 2026-10-19
Spec: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0)
Stage: P0 spike, risks R1 and R2

## R1 - `lm_video_download` atomic writes and segment hooks

Audited package: `lm_video_download` 1.0.0, resolved from pub.dev.

### Findings

1. **No per-segment write hook.** The public task surface
   (`lib/src/models/models.dart`, `HlsDownloadTask`) exposes aggregate progress
   and state streams only. There is no callback for a completed segment, no
   checksum hook, and no injectable segment store. Open question Q1 resolves to
   **No**.
2. **Segment writes are not atomic.** `lib/src/downloader/hls_download_task_impl.dart:330`
   writes decoded bytes directly to `segment_$index.ts` with
   `writeAsBytes`. There is no `.tmp` file, no flush, and no rename. A process
   kill during this write can leave a non-empty partial segment at the final
   path. This violates spec FR-6.1 and invariant INV-3.
3. **Resume validates presence, not integrity.**
   `lib/src/downloader/hls_download_task_impl.dart:272-282` treats a segment as
   complete when the file exists and has length greater than zero. It never
   compares a checksum. A truncated segment is therefore skipped on resume.
   This violates spec FR-6.3 and FR-6.4.
4. **Metadata is not per-segment durable.** `_saveMetadata` runs on state
   transitions, not after each segment write. Resume correctness depends on the
   file scan in finding 3, which has no integrity check.
5. **Useful primitives are exported.** `lib/lm_video_download.dart` exports
   `HlsParser`, `HlsDecryptor`, `StorageManager`, and `remuxTsToMp4`. These can
   be reused without using the package download scheduler.

Source receipts:

```
lib/src/downloader/hls_download_task_impl.dart:272-282  resume = exists && length > 0
lib/src/downloader/hls_download_task_impl.dart:330-331  writeAsBytes(final path)
lib/src/downloader/hls_download_task_impl.dart:528-549  metadata on state change
lib/src/models/models.dart                              no segment-level hook
```

### Decision

Do **not** use `HlsDownloader` for product downloads. Implement an app-owned
download engine that reuses the exported parser, AES-128 decryptor, and remuxer
primitives, and owns the segment store contract from spec section 8.2:

- write `seg_XXXXXX.ts.tmp`, flush, then atomic rename;
- record byte length and SHA-256 in a per-task manifest;
- on resume, re-download any missing or checksum-mismatched segment;
- emit per-segment progress and allow bounded worker concurrency.

This follows the A1 fallback in spec section 3.3 ("fork/extend package") without
maintaining a package fork.

### Verification

A spike implementation of that contract exists at
`lib/spikes/segment_store_spike.dart`, with tests at
`test/segment_store_spike_test.dart`:

- atomic write leaves no `.tmp` file and records a SHA-256 digest;
- resume lists only missing segments;
- resume re-downloads a checksum-mismatched segment;
- a partial `.tmp` file is ignored on resume.

Receipts: `docs/evidence/p0/test.txt`, `docs/evidence/p0/analyze.txt`.

## R2 - Cloudflare WebView clearance

### Result

WebView clearance works against the live site. The challenge was detected on
first load, solved in the same WebView, and `cf_clearance` was captured through
native `CookieManager`. A cold relaunch loaded the site directly with the
persisted cookie.

Observed sequence:

| Step | Observation |
| :--- | :--- |
| First load, ~20 s | `challenge: true`, no `cf_clearance` |
| Same session, ~60 s | `CLEARED`, `cf_clearance: true`, page content rendered |
| Force-stop and relaunch | `CLEARED` without a new challenge |

Cookie names observed: `SERVERID`, `XSRF-TOKEN`, `animepahe_session`,
`cf_clearance`, `latest`. Cookie values were not logged or copied.

Captured User-Agent:

```
Mozilla/5.0 (Linux; Android 16; sdk_gphone64_x86_64 Build/BE4B.251210.005; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/134.0.6998.135 Mobile Safari/537.36
```

### Environment

- Emulator: `Medium_Phone_API_36.1`, x86_64, Android 16 (API 36)
- WebView: `com.google.android.webview` 134.0.6998.135
- App build: debug APK, package `com.pahebatcher.pahebatcher`
- PoC screen: `lib/poc/clearance_poc_screen.dart`

### Evidence files

- `docs/evidence/p0/p0-r2-01-challenge.png` - challenge state before clearance
- `docs/evidence/p0/p0-r2-02-cleared.png` - cleared state with site content
- `docs/evidence/p0/p0-r2-03-cold-relaunch.png` - cleared after cold relaunch
- `docs/evidence/p0/checksums.txt` - APK and screenshot SHA-256

## Exit criteria

| Risk | Status | Basis |
| :--- | :--- | :--- |
| R1 - package atomic writes | Resolved | Package audit, documented decision, spike tests green |
| R2 - Cloudflare WebView solver | Resolved on emulator | Live clearance, cookie capture, cold-relaunch persistence |

Environment deviation: the spec targets Android 14 (API 34), but only an API 36
emulator image is installed. A physical API 34 arm64 run is still required
before release acceptance. That is recorded as an open loop, not hidden.

Phase 0 gate: met for implementation planning. Phase 1 may start.
