# Phase 3.5 Evidence

Date: 2026-10-21
Spec: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended)
Stage: P3.5 utility slices between P3 downloads and P4 playback.

P3.5 was added by the developer after testing the app during P3. After using
the build, manual watchlist add/remove and Downloads grouped by series felt
right to add before playback work. P3.5 covers only those two slices. It does
not include the P5 watchlist reconciliation, new-episode checks, auto-download,
deleted-episode memory, or session-ID relinking.

## Manual watchlist

A saved entry stores the anime snapshot (session id, title, page URL, poster,
year, type, episode count) and an `addedAt` timestamp in
`documents/watchlist.json`. Entries are deduplicated by normalized title.
Writes use a temporary file and atomic rename; a missing or corrupt file loads
as an empty list.

Users add or remove a series by long-pressing a search result or tapping the
bookmark button on the anime detail screen. The Watchlist tab lists saved
series, opens the detail screen on tap, and removes entries from the row
action.

Tests: 5 repository tests cover missing files, roundtrip, atomic write cleanup,
corrupt JSON, and invalid entries. 3 widget tests cover long-press add, detail
toggle, and list/remove. The app shell test overrides the repository so the
tab does not depend on `path_provider` during widget tests.

Device check on the TECNO KL6: long-press added a series with a bookmark badge,
the Watchlist tab listed it, tapping opened the detail screen with a filled
bookmark, removing it emptied the list, and a re-added entry survived a
force-stop and relaunch.

Evidence: `docs/evidence/p3_5/watchlist/00-search-bookmark.png`,
`01-watchlist-persisted.png`, and `02-detail-bookmark.png`.

Command receipts at the watchlist commit:

```
flutter analyze
No issues found!

flutter test --concurrency=1
+117: All tests passed!

flutter build apk --release --target-platform android-arm64
✓ Built build/app/outputs/flutter-apk/app-release.apk (23.6MB)
```

APK SHA-256:
`09bee593d13a98d2f74c1a54026ef0b0234620ec7ad95f232417866c3a93f626`.

## Downloads grouped by series

The Downloads tab groups tasks by normalized series title, falls back to the
anime session id when the title is empty, and sorts episodes ascending with SUB
before DUB. Each group shows a poster, title, download count, and per-state
counts. Groups can collapse and keep that state through task updates and tab
switches. Group order uses the newest task creation time, so a running download
does not reorder the list as progress changes.

Tests: 4 domain tests cover normalization, episode sorting, poster selection,
group order, and state counts. 1 widget test covers grouping and collapse.

Device check on the TECNO KL6: two series were downloaded manually through the
app, with two episodes each. The tab showed `2 downloads · 2 done` per group,
correct posters and episode numbers, and tapping a header collapsed it. After a
force-stop and relaunch both groups and all four tasks returned.

Evidence: `docs/evidence/p3_5/downloads-grouping/00-grouped.png`,
`01-collapsed.png`, and `02-relaunch.png`.

Command receipts after grouping:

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

## Open loops

- Watchlist is manual only. Reconciliation, new-episode checks, auto-download,
  deleted-episode memory, and session-ID relinking remain P5.
- Grouping merges series by title, so two different series with the same title
  share one group.
- P3 T-10 remains open; the 30-minute foreground-service soak is scheduled
  next.
