# Phase 2 Evidence

Date: 2026-10-19
Spec: `spec_flutter_pahebatcher.md` (PBM-SPEC-001, v1.0, amended — see below)
Stage: P2 search and clearance. Exit criteria: search results render, episode
listing renders, on-device.

## What was built

- Domain models: `Anime`, `AnimeRelease`, `AnimeDetail`, `StreamInfo`.
- Error taxonomy: sealed `AppException` (`NetworkException`,
  `ChallengeRequiredException`, `ParseException`, `ExtractionException`,
  `StorageException`, `ClearanceExpiredException`).
- `PaheHttpClient` with the spec 11.2 retry policy (5 attempts, exponential
  backoff capped at 30s, ±20% jitter, no retry on 4xx except 403/429,
  Retry-After honored on 429). 403 invalidates clearance and raises
  `ChallengeRequiredException`.
- `WebViewFetchTransport` (transport amendment, see below): site requests run
  inside a hidden WebView via `fetch()`.
- Scraping: `AnimePaheParser` (search/release JSON, audio heuristics, Kwik
  link extraction with strict host allowlist), `KwikExtractor` (JS unpack
  port, multi-round eval unwrap, source fallback).
- `DefaultAnimePaheRepository`: host rotation (`.pw`, `.com`, `.org`),
  paginated releases, search TTL cache, `resolveStream` via Kwik (outer page
  only; see open loops).
- UI: search screen with debounce and poster grid, anime detail with episode
  list, order toggle and infinite scroll, challenge screen (WebView capture,
  manual-replace dialog), manual clearance form, settings clearance tile.
- Providers: network, search, anime detail (Riverpod).

## Spec amendment (approved 2026-10-19)

Device testing proved Cloudflare rejects Dart/dio requests with HTTP 403 even
with a valid `cf_clearance` and the WebView's exact User-Agent, while Chrome
and the app's WebView load the same API successfully on the same emulator.
Raw receipts:

```
I flutter : PaheHTTP animepahe.pw/api attempt=1 cookie=true ua=Mozilla/5.0 (Linux; Android 16; sdk_gphone64_x86_64 Build/BE4B.251210.005; wv) ... Version/4.0 Chrome/134.0.6998.135 Mobile Safari/537.36
I flutter : PaheHTTP 403 body: <!DOCTYPE html>
```

The product owner approved routing all animepahe.pw requests through a hidden
WebView `fetch()` transport (`WebViewFetchTransport`) that shares the challenge
WebView's cookie jar and TLS stack. Dio remains the transport for Kwik and
non-site hosts. Spec 8.1 has the amendment note; the "dio UA MUST equal the
captured WebView UA" guardrail now applies to the WebView transport's
configured User-Agent.

## Defect found and fixed during this round

Infinite scroll called `controller.loadMore()` from `ListView.itemBuilder`,
which mutated a Riverpod provider during build and threw
`Tried to modify a provider while the widget tree was building` on the device
(no page 2 request, spinner stuck). Fix: `NotificationListener` +
post-frame callback in `anime_detail_screen.dart`. Re-verified on device:
pagination advanced 30 → 90 → 120 releases with no exceptions.

## Command receipts

`flutter analyze`: no issues found (run after every batch; final run clean).

`flutter test`: 63 tests, all passed. Full log at
`docs/evidence/p2/test.txt`. New suites: TTL cache, clearance repository,
HTTP client (fake adapter), parser, Kwik extractor, search/cancel behaviour,
search and detail widget flows.

Debug APK SHA-256 in `docs/evidence/p2/checksums.txt`.

## Device run (emulator)

Environment: `Medium_Phone_API_36.1`, x86_64, Android 16, headless with
SwiftShader. Debug APK installed over the P1 build (same signing key).

| File | Shows |
| :--- | :--- |
| `01-anime-detail.png` | Naruto detail: title, 2002 · TV · 220 episodes, SUB chip, 90 releases after paging, Episode 31 |
| `02-order-ascending.png` | Order toggle switched to oldest-first |
| `03-search-results.png` | Search "naruto" grid: Naruto, Naruto Shippuden, movies |
| `04-pagination.png` | 120 releases loaded after repeated scroll, Episode 15 at bottom |
| `05-chrome-reaches-api.png` | Chrome (same emulator) loading the API JSON, proving browser-stack access |

Transport receipts from `adb logcat` during the verified run:

```
I flutter : PaheHTTP animepahe.pw/api attempt=1 cookie=false ua=... Chrome/134.0.0.0 Mobile Safari/537.36
I flutter : WebViewFetch ready ua=default
I flutter : WebViewFetch animepahe.pw/api status=200
I flutter : PaheHTTP animepahe.pw/api status=200
```

Note: `cookie=false` is expected here because the hidden WebView attaches
cookies itself; the Cookie header is injected only on the Dio path.

## Exit criteria

| Criterion | Status | Basis |
| :--- | :--- | :--- |
| Search renders results on device | Met | `03-search-results.png`, status=200 receipts |
| Episode listing renders on device | Met | `01-anime-detail.png`, 220 episodes, pagination to 120 releases |
| Clearance recovered on 403 | Met | 403 invalidates, challenge screen recaptures, search succeeds afterwards |
| Analyzer and tests green | Met | receipts above |

## Open loops

- `resolveStream` (Kwik) is implemented but not verified end-to-end on device:
  no UI path reaches it in P2 (downloads arrive in P3).
- Poster images render as placeholders on the emulator; likely network image
  fetching via the default Dio path hitting the same Cloudflare block. To be
  resolved with the thumbnail pipeline in a later phase.
- Manual-entry clearance and expiry behaviour are covered by unit tests but not
  by device screenshots.
- Physical API 34 arm64 device still not tested (carried from P0/P1).
- The 403 body inspection log is truncated to 200 chars by design; full
  Cloudflare block page text is not archived.
