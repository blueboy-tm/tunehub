# Playback — historical Goal 5 baseline

> Historical record preserved for regression context. The current contract is
> [Playback, queue and offline media](PLAYBACK.md). The statements about no
> queue, source switching, history or offline downloads applied to Goal 5 only.

Later queue recovery is specified in [collection queue recovery](../goals/07/7.5B-collection-queue.md).

Integrated in master via PR #11 (c3985a1). This describes the baseline, not the planned Goal 6 features.

- A separate session-scoped Riverpod controller uses existing primary track links and current provider priority. Spotify is metadata only. Disabled sources, unverified candidates and alternate editions are not selected automatically. Explicit Possible Sources use their own provider/native ID/title, not a promoted canonical identity. No name-search or cross-provider automatic fallback.
- Existing `MediaExtractor` is reused, including its provider-policy gates, native runtime and update leases. One extraction at a time; latest tap wins, stale results discarded. Playback context is session-only and native diagnostics expose fixed application errors. Existing DRM and provider access restrictions apply.
- A native `media_kit` audio adapter plays direct HTTPS files or HLS as they stream through a session-owned IPv4 loopback listener. The listener forwards byte ranges and resolves HLS references against the final manifest URL after redirects. libmpv receives opaque local URLs and its on-disk cache is disabled. Audio-only formats are preferred, followed by combined streams with audio. Fragment-only DASH is excluded. Expiring URLs are rejected and retry resolves again.
- Playback applies allowlisted global and format-specific headers to the selected format origin, with case-insensitive format precedence. Raw Cookie, Authorization, proxy and other arbitrary headers are excluded under the public-source policy. The anonymous cookies yt-dlp serializes in its format JSON are retained in memory with domain, path, expiry and Secure checks. A response can update cookies for its own origin. Cross-origin CDN requests establish their own context. An explicit account cookie file remains outside public playback, and cookies yt-dlp does not serialize for the selected stream are unavailable to the relay.
- Upstream requests require HTTPS on port 443 with normal certificate verification and a publicly routed destination. The relay binds to IPv4 loopback only and macOS release builds carry the sandbox network server entitlement for that listener. HLS manifests are size-limited and support ordinary variants, segments, initialization maps and identity AES-128 keys. Playlist variables, content steering and non-identity encryption are unsupported. CDN chains that require extractor credentials to cross origins can fail.
- Persistent mini-player, play/pause/seek/stop, buffering/error/retry. A track with no eligible source opens details and remains unplayable. View details remains in the track actions menu. Explicit candidate Play is separate from opening the browser.
- Now Playing supports eligible audio/video variants and staged quality switching (preserving the previous working session on failure). A direct opening 403 may use an eligible HLS rendition of the same YM/Y source. Mobile audio_service/audio_session expose system controls and artwork; see [mobile background audio](MOBILE-BACKGROUND-AUDIO.md). No queue/listening history persistence, cross-source switching or fallback, or offline downloads. Video-background continuity is not yet established.

Dependencies: see app/pubspec.yaml and app/pubspec.lock for pinned media_kit, media_kit_video, media_kit_libs_video, audio_service and audio_session. Linux needs system libmpv (`sudo apt install libmpv-dev mpv` on Debian/Ubuntu). Upstream lists Android, iOS, Linux, Windows, macOS. Native Windows ARM64 playback is NOT established; treat Windows ARM64 as unresolved, not as supported. Platform and codec compatibility require native smoke tests; do not claim all five tested. Review libmpv/FFmpeg and bundled native-library redistribution requirements before distributing app builds.

Host verification: run root and app analyzers before changes, then resolve dependencies and format new/changed Dart files, `flutter analyze`, `flutter test test/playback_test.dart`, existing Flutter suite. Verify search/album taps, detail access, Spotify only, provider disable, rapid track switches, MP3/HLS, pause/seek, and native build/smoke per OS. Adapt any existing tests whose old assertion was track tap opens detail; detail now has an explicit action. Playback HTTP regressions use sanitized loopback fixtures. Native smoke remains a separate check on each platform.

## Startup performance

The shared playback controller stages a fresh native player while the authorized
resolver runs. The player receives no media URL or relay session before a valid
format is selected and the provider policy is rechecked. Superseded, disabled,
failed and empty resolutions dispose the unopened player within the serialized
queue; extraction remains single-flight. HLS fallback and quality switching
retain their existing selection and lease rules.

Debug-only `playback.timing` records `resolve_ready` (request through eligible
format selection) and `first_ready` (first ready and playing player snapshot,
not a measurement of audible output). `elapsed_ms` is measured from the
original request even across a direct-to-HLS fallback. `attempt_ms` measures
the current attempt separately; fallback attempts are marked explicitly.
Only fixed stage names, elapsed milliseconds, provider labels and a fallback
flag are logged. No media URLs or credentials are included.

For native validation on Linux, Windows, macOS, Android and iOS, use at least
five distinct tracks per supported provider after startup; separately record
first playback, subsequent playback, and a restart. Report median and range
for resolve and first-ready times, selected runtime version, platform/device,
and network conditions. Include rapid track switching and provider disable
smoke checks. The current goal is approximately five seconds or less for
resolve under ordinary network conditions, not a guaranteed network SLA.
