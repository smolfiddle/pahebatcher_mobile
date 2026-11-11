# V1.1.2 Fix Evidence — 2026-11-11

Branch: fix/pbm-1.1.2-downloads-ux (fast-forwarded to main)
Build: 1.1.2+5 (versionName 1.1.2, versionCode 5), arm64 debug and release
Status: released 2026-11-11 as v1.1.2, tag c4d2f1f, asset
PaheBatcher-Mobile-v1.1.2-arm64-release.apk.

## Reported defects

1. Episodes download again when AnimePahe rotates a session, and the new copy
   can replace or duplicate the old file.
2. Failed episodes on the search-series detail page and the local series page
   required a manual Retry.
3. Download all / Download range were hidden in the upper-right three-dot
   menu.
4. README and screenshots were stale and hard to approach.
5. Search had no recent-search history.

## Fixes

### 1. Stable episode identity and no overwrite

The old dedupe key included animeSessionId. AnimePahe rotates that ID, so the
same episode returned as a new task and downloaded again. The registry now
checks, in order:

- exact dedupe key (session + episode + audio + edition);
- library identity (sanitized series title + episode + audio + edition),
  independent of the rotating session ID;
- an existing public file found through MediaStore for the same episode name,
  including legacy "name (1).mp4" copies.

A completed library match is reported as already present and never queued.
A stale failed task is retargeted at the fresh release instead of creating a
second downloader.

Publishing now carries the task ID as MediaStore TITLE owner metadata. If a
file for the same episode exists and is owned by another task, the existing
URI is returned; nothing is deleted. Only the owning task may replace its own
file. On Android 9 and older, an existing episode is reused and never
overwritten. Posters still replace as a single series poster.

**Device evidence of the original bug:** the registry contained two completed
E1 tasks for the same series with different animeSessionId values, and the
public folder contained both E002 - SUB.mp4 and E002 - SUB (1).mp4, each
131,782,141 bytes.

### 2. Page-level auto-retry

A new AutoRetryFailed widget runs once when the Anime Detail page or local
series page opens. It re-queues that series' failed tasks with a fresh budget,
shows a snackbar, and respects a queue-wide manual pause. It does not loop
while the page stays open; the existing per-task retry policy still owns the
in-page attempts.

### 3. Visible batch actions, no overflow menu

The detail page has two real buttons under the series header:

- Download all (SUB) or Download all (DUB), based on availability;
- Range, with from/to and audio choice.

The old three-dot batch menu was removed. The app bar now only has the
watchlist bookmark. The buttons use the same queue path as the old menu.

### 4. Recent searches and search polish

Search remembers the eight most recent successful queries, newest first,
persisted through SharedPreferences. The idle screen shows removable chips,
Clear all, the PaheBatcher logo and the normal empty-state copy. Tapping a chip
fills the field and starts the search. A loading spinner replaces the old
blank body while a query resolves. ErrorView is scrollable so the challenge
screen no longer overflows when the keyboard is open.

### 5. README and artifact naming

README was rebuilt around: at-a-glance table, nine captioned screenshots,
what-is-new, download safety model, install, quick start, architecture,
development, known limitations and documentation. The screenshots live in
docs/evidence/v1_1_2/.

tool/package_apk.sh produces official names:

    dist/PaheBatcher-Mobile-v1.1.2-arm64-debug.apk
    dist/PaheBatcher-Mobile-v1.1.2-arm64-debug.apk.sha256

The default app-debug.apk / app-release.apk names are no longer what the user
installs from this project.

## Verification

### Static checks

    $ flutter analyze
    No issues found! (ran in 19.7s)

    $ flutter test
    00:31 +164: All tests passed!

New tests cover:

- same episode under a rotated session is not downloaded twice;
- an existing public file is registered as completed, not downloaded;
- publish owner is passed for episodes and absent for posters;
- recent searches are newest-first, case-deduplicated, limited to eight,
  removable and clearable.

### Build and install

    $ flutter build apk --release --target-platform android-arm64
    ✓ Built build/app/outputs/flutter-apk/app-release.apk (23.8MB)

    $ tool/package_apk.sh release arm64
    dist/PaheBatcher-Mobile-v1.1.2-arm64-release.apk

Release SHA-256:
bec4e6c13d9a3cdf2e3305f515aa9f161bc5ecee539f7c19b469aabb3f7c85d6

Debug SHA-256 (device test build):
fd5b3117b7750911aee017089cccf97ed129f5c64f97f6ef1299240fd4896571

Both were installed on TECNO KL6 over the existing app without clearing data:

    versionName=1.1.2
    versionCode=5

### Device flows

- Download all on a 6-episode series with 5 completed episodes produced:
  "1 queued · 5 already present". Only the genuinely new episode was queued;
  the five existing files were not touched. Screenshot: 09-dedupe.png.
- Download range opened the from/to/audio dialog and listed the available
  audio. Screenshots: 03-detail-actions.png (button layout) and
  11-range-dialog.png.
- A task was forced to failed (autoRetries=3), then the local series page was
  opened. The snackbar "Retrying failed episode automatically" appeared and
  the task moved to Resolving stream / queued with autoRetries reset to 0.
  Screenshot: 08-auto-retry.png.
- Recent searches showed removable chips and Clear; removing one persisted
  and Clear emptied the store. Tapping a chip filled the field and ran the
  search. Screenshot: 04-recent-searches.png.
- The search challenge screen was opened from a real Cloudflare error and
  solved; the search then returned results. ErrorView fit without the previous
  70-pixel overflow. Screenshot: 10-challenge-error.png.
- The detail app bar has only the bookmark; no three-dot batch menu.

## Open loops

- Duplicate files created before 1.1.2 are not deleted automatically. The new
  build refuses to create more; the user can remove the old copies manually.
- Page auto-retry runs once per page open. Re-opening a page retries a still
  failed task again; this is intentional recovery, not an infinite loop.
- Streaming was not re-soaked in 1.1.2; the 1.1.1 backpressure fix is
  unchanged.
- Some releases still fail Cloudflare/Kwik and need the in-app clearance flow.
- Release signing remains the existing debug signing config; production
  signing is still a human gate.
- Build warnings about compileSdk 35 versus plugins requesting 36 are
  non-blocking; both debug and release builds succeed.
