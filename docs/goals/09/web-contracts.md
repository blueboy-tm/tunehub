# Web contract regression and diagnostics

The recommendation milestone was accepted on macOS, and the owner asked
for equivalent checks of the remaining web-dependent components.

## Inventory and coverage

| Production dependency | Deterministic offline regression coverage | Live diagnostic |
| --- | --- | --- |
| YouTube Music anonymous SDK: search, artist/channel releases, track and album tracklists | `search_test.dart`, `goal3_provider_test.dart`, `ym_catalog_coverage_test.dart`, `ym_discography_contract_test.dart`, `catalog_paging_test.dart` | Real search (tracks/artists/albums), exact track, artist catalog, release detail; the separate Goal 8 radio contract also exercises native related artists/profile metadata. |
| YouTube SDK and public HTML: search, video owner, selected Videos tab, playlist/continuation metadata | `youtube_page_test.dart` covers old/new raw card shape, malformed data, wrong channel/tab, direct continuation and dedup; `detail_test.dart`, `search_test.dart` cover identity and catalog rules. | Public video/owner and search, actual Videos HTML parsed directly with production page headers and diagnostic reason, public artist/playlist catalogs through the adapter. |
| Spotify anonymous web embed bootstrap, search and GraphQL catalog | `spotify_tracklist_test.dart` covers observed split credits, paging and refusal; new `web_provider_resilience_test.dart` covers changed embed, non-anonymous session rejection and changed response envelope. | Search tracks/artists/albums and fixed public track, artist and album catalog detail. |
| SoundCloud public web bootstrap, search, profiles/tracks/sets | `goal3_provider_test.dart` covers HTML/JS bootstrap and search paging; `catalog_paging_test.dart` checks continuation host and recovery; new resilience tests reject missing bootstrap and foreign script. | Public track/artist/playlist details and the three search sections. |
| Bundled yt-dlp, audio/video format parsing, failure classification, HTTP and source switch | `app/test/media_extraction_test.dart` including changed JSON/no-format regression; `playback_diagnostics_test.dart`, `playback_http_session_test.dart`, `playback_quality_test.dart`, `playback_source_switch_test.dart`; runtime signature/lease tests in package. | Real signed bundled extractor runtime, public YouTube, YouTube Music and SoundCloud metadata-only extraction; no downloads, cookies, geo workaround, retries or signed URL output. |
| Recommendation and regional data | Goal 8 keyless, radio, charts, Home and queue tests | Separate 12 public recommendation contracts in `test/live_recommendation_contract_test.dart`. |

## Run from repository root

```sh
# Deterministic, no internet; uses existing and new focused regressions.
bash app/tool/check_web_contracts.sh

# Three independent live opt-in commands. A broken service is reported,
# not worked around; do not automatically retry refused or rate-limited hosts.
bash app/tool/check_web_contracts.sh --live-discovery
bash app/tool/check_web_contracts.sh --live-extraction
bash app/tool/check_web_contracts.sh --live-recommendations
```

The extraction command defaults to the built Debug macOS bundle runtime.
On a different build/platform set `TUNEHUB_RUNTIME_DIR` to an appropriate
verified bundled runtime directory. No system yt-dlp or personal credentials
are used. Tests only inspect public metadata; stream URLs and raw responses
are not printed. The standard Dart/Flutter suite skips live tests unless
their explicit opt-in environment variables are set.

The live stage names identify the operation (search, artist/track/album
detail, HTML parser, runtime, format parsing) and output safe classification:
network/TLS/timeout/HTTP refusal, schema/coverage, identity or extraction
failure code. A partial catalog warning is reported separately from a missing
root or required actual tracks. A bounded sample cannot prove global
availability; catalog availability and API shapes may change. A failing
live check is not authority to bypass access, authentication or TLS.

## Verification (2026-12-23)
- Deterministic focused provider parser tests 34 passed; extraction 9 passed.
- Live discovery final run: 11 passed covering all four discovery providers.
  Some catalog detail sections were explicitly partial (small test limits);
  required root and track identities were present. The initial topic
  channel videos page had no matching cards; the fixed verified artist-owned
  page and previously documented public playlist both passed. No production
  scraping code was changed.
- Live bundled extraction: 4 passed (runtime verified, Y 39 formats,
  YM 39 formats, SC 2 formats, each usable non-preview/clear audio metadata).
- Goal 8 live tests previously passed 9/12; the rest were upstream TLS
  and safe stop. No new credentials or TLS bypass. Production platform
  acceptance and provider terms review remain separately scoped to Goal 9.

Final one-command offline verification: 89 provider/catalog tests, 60
media extraction/playback tests, 26 recommendation-core tests and 68
recommendation-app tests passed (243 tests across these focused suites).
The 11 discovery and 4 extraction live tests were confirmed skipped on
normal invocation without opt-in. Dart and Flutter analyses clean.
