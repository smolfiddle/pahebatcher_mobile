# User-Feedback Fix Evidence — 2026-12-07

Source: user reports on the Reddit release thread (Moto Edge S / Android 12,
plus DUB/SUB and player-support reports). One fix round, TAM Stage 8:
diagnose → fix → re-verify. No scope growth beyond the five reported items
plus one stale-version literal found in the same pass
(`settings_screen.dart` About said 1.1.2 while `pubspec.yaml` is 1.2.4+10).

## Gates (run on the final tree)

- `flutter analyze` → `No issues found! (ran in 7.9s)`
- `flutter test` → `00:28 +194: All tests passed!`
  (187 pre-existing + 7 new: navigation-bar color, per-series audio
  selector, 3 watchlist-audio, 2 resolver-fallback)
- `flutter build apk --debug --target-platform android-arm64` →
  `✓ Built build/app/outputs/flutter-apk/app-debug.apk` (92 MB).
  The merged manifest in the built APK contains
  `pahebatcher_notification_icon` (`aapt2 dump xmltree`, verified).
- `git status` clean except this round's files; no signing material,
  keys, or `key.properties` touched or added (secret audit: only source,
  manifest, styles, README/spec/AGENTS, tests, and this doc changed).

## 1. Black navigation-bar strip (Moto Edge S, Android 12)

Diagnosis: no `navigationBarColor` in any `NormalTheme`, and Android 12's
default navigation-bar contrast enforcement draws a dark scrim behind the
gesture bar. The in-app tab bar rendered above a black system strip.

Fix:

- `lib/theme/app_theme.dart`: explicit `navigationBarTheme` background
  (`surfaceContainer`) so the in-app bar's color is a known token.
- `lib/app.dart`: `MaterialApp.builder` wraps the app in an
  `AnnotatedRegion<SystemUiOverlayStyle>` painting the system bar with
  that same color, `systemNavigationBarContrastEnforced: false`.
- All four `NormalTheme` styles (`values`, `values-night`, `values-v31`,
  `values-night-v31`) set `navigationBarColor` to the splash color
  `#FF141214` (pre-first-frame) and `enforceNavigationBarContrast=false`.

Gate: new widget test asserts the region's color equals the
`NavigationBarTheme` background and contrast enforcement is off.

## 2. White square in the downloads notification

Diagnosis: the completion and stream notifications already use the
monochrome `ic_stat_download` drawable, but `flutter_foreground_task`
10.0.0 defaults its small icon to the application (launcher) icon when no
`NotificationIcon` is passed (`ForegroundService.getIconResId` →
`appInfo.icon`). As a small icon that renders as a white square — exactly
the reported bug, and a violation of spec 9.3 (monochrome notification
icon).

Fix:

- `AndroidManifest.xml`: `<meta-data
  android:name="pahebatcher_notification_icon"
  android:resource="@drawable/ic_stat_download"/>`.
- `lib/services/download_notification_service.dart`: passes
  `NotificationIcon(metaDataName: 'pahebatcher_notification_icon')` on
  both `startService` and `updateService`.

Note: the plugin has no progress-bar API for the foreground notification,
so the "download in progress" indication stays the existing text line
(`N downloading · M%`); only the icon was wrong.

## 3. DUB requested, SUB downloaded

Three separate paths could produce this; all three are fixed:

1. **No per-series selector.** Batch/single defaults came only from
   Settings; the detail header's SUB/DUB chips were display-only.
   `anime_detail_screen.dart`: chips are now `ChoiceChip`s when the series
   offers >1 audio. The choice (not persisted; defaults to the configured
   audio) drives Download all, Range preselection, multi-select,
   single-episode dialog preselection, and Stream. The config is now also
   *watched* in `build`, so the batch label can't go stale while the
   screen is open.
2. **Silent resolver substitution.** With no `#resolutionMenu`, the first
   Kwik link was used while keeping the requested audio label.
   `animepahe_repository.dart`: a single distinct link resolves at the
   feed release's audio; several distinct unlabeled links now throw
   `AudioUnavailableException` instead of guessing.
3. **Watchlist check always queued SUB.** `_checkOne` picked the
   lowest-index release per episode and `entry.check.audio`/AppConfig
   were never consulted, despite the 2026-12-01 amendment requiring
   AppConfig inheritance. `watchlist_check_service.dart` now takes a live
   `configuredAudio` callback (wired in `watchlist_providers.dart`),
   falls back to the persisted entry setting, and queues that audio's
   release when offered. Also: a failed per-episode availability probe no
   longer collapses the offer to the visible SUB release — series-level
   availability is unioned in (`_enqueueEpisode`).

Gate: widget test (chip tap flips `Download all (SUB)` → `(DUB)`),
resolver tests (multi-link fails honestly; single link resolves as DUB),
watchlist tests (configured DUB queued; SUB fallback when episode lacks
DUB; persisted entry audio honored).

## 4. Streaming without mpv (VLC / Next Player / Kee Player)

Diagnosis: `openStream` pinned `is.xyz.mpv` and errored
`player_missing` when absent — "it says not supported". Downloaded files
already used the generic chooser.

Fix (`MainActivity.kt`): mpv pinned intent first, unchanged. The chooser
fallback (`Intent.createChooser`, `video/*`) runs **only** on
`ActivityNotFoundException` from the pinned intent, so mpv-installed
devices see byte-identical behavior. Only if the chooser also finds
nothing does the app report no player and the Dart layer stops the proxy.
Spec 8.4 amended (2026-12-07) accordingly; episode sheet subtitle now
reads "Open in your video player".

Known risk (recorded, not hidden): non-mpv players vary in loopback-HLS
handling; mpv remains the tested preference. Some players may also not
keep requesting segments once backgrounded — the existing
`mediaPlayback` foreground service mitigates the same way it does for mpv.

## 5. Release-asset confusion (two APKs + checksums)

Diagnosis: each release attaches the ~24 MB release APK, the ~96 MB debug
APK (build evidence), and two `.sha256` text files. Users reasonably ask
which APK to install when both look installable.

Fix:

- `tool/package_apk.sh`: release artifacts drop the `-release` suffix
  (`PaheBatcher-Mobile-vX.Y.Z-arm64.apk`) from the next packaging, so the
  installable file is the one *without* a qualifier; debug keeps
  `-debug`. Older releases keep their `-release` names.
- README (top "Download" section): states which file to install, that the
  debug APK is developer evidence to ignore, and that `.sha256` files are
  text checksums, not installable. Build-from-source paths updated.

Not changed (maintainer gate): whether future releases keep attaching the
debug APK at all. That is a Stage 9 release decision; the rename + README
make the current layout unambiguous either way.

## Open loops (honest list)

- **No device verification this round.** `adb devices` was empty. Still
  needs hardware passes: (a) Android 12 gesture-bar color on a Moto-class
  device, light + dark themes; (b) notification shade icon during an
  active download; (c) streaming via VLC/Next Player/Kee Player without
  mpv installed; (d) a live DUB download on a dual-audio series and a
  watchlist check with DUB configured.
- The resolver's multi-link honest failure could affect a play page that
  lists several same-audio Kwik links without a resolution menu (none
  observed in current fixtures); it fails loudly rather than mislabeling,
  per the existing AudioUnavailable design.
- `dart format` (pinned toolchain) reflowed whitespace in touched files;
  no semantic changes from formatting.
