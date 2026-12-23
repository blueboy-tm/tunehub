<div align="center">
  <img src="app/assets/branding/tunehub/svg/mark-color.svg" width="108" alt="TuneHub logo">

  <h1>TuneHub</h1>

  <p><strong>Many sources. One sound.</strong></p>
  <p>A native, local-first music discovery and playback experience built with Dart and Flutter.</p>

  <p>
    <img alt="Flutter" src="https://img.shields.io/badge/Flutter-native-02569B?logo=flutter&logoColor=white">
    <img alt="Dart" src="https://img.shields.io/badge/Dart-core-0175C2?logo=dart&logoColor=white">
    <img alt="Platforms" src="https://img.shields.io/badge/platforms-mobile%20%7C%20desktop-5965E0">
    <img alt="Version" src="https://img.shields.io/badge/version-1.0.0-brightgreen">
    <img alt="Status" src="https://img.shields.io/badge/status-pre--release-orange">
  </p>

  <p><a href="https://github.com/blueboy-tm/tunehub/releases/tag/v1.0.0"><img alt="Download TuneHub 1.0.0 Preview" src="https://img.shields.io/badge/Download-TuneHub%201.0.0%20Preview-5965E0?style=for-the-badge&logo=github&logoColor=white"></a></p>
  <p>Windows · macOS · Android · iOS · Linux<br>Choose the appropriate asset and read the installation instructions on the <a href="https://github.com/blueboy-tm/tunehub/releases/tag/v1.0.0"><strong>application release page</strong></a>.</p>

  <p><a href="#features">Features</a> · <a href="#music-sources">Music sources</a> · <a href="#architecture">Architecture</a> · <a href="#getting-started">Getting started</a> · <a href="#testing">Testing</a> · <a href="#release-status">Release status</a></p>
</div>

TuneHub brings music metadata, discovery, native playback and a personal library into one application. Explore artists and albums across providers, find alternate versions of a recording, listen to available sources, and keep your music organized on your own device. Personalized discovery and contextual radio help you find what to play next.

There is no mandatory TuneHub account, hosted backend or personal API key. The project is currently in development; **features through Goal 8 are integrated in the 1.0.0 application source milestone; production release validation is still pending.**

## Features

### Discovery & search

- Unified, progressive search across YouTube Music, YouTube, SoundCloud and Spotify, with separate track, artist and album results.
- Artist profiles, discographies, album details, release tracklists, contextual artwork and original provider pages.
- Cross-provider recording identity: verified matches are consolidated; alternate recordings and uncertain matches remain distinguishable rather than being silently substituted.
- Discover missing sources, refresh metadata, inspect available providers, and control provider priority and availability.
- Recent views and listening history are distinct; navigation, filters and sorting support both narrow and wide layouts.

### A home feed that learns from listening

- Automatic personal shelves based on local listening history and saved music. Distinct interests produce distinct recommendation groups, without hardcoded genres or artist lists.
- Listen again, discover new artists with profile artwork, and open a shelf's **View more** page to continue exploring related music without duplicated results.
- Regional charts based on the device's locale or an optional selected country, with a clearly labeled global fallback when needed.
- Recommendations use a combination of public music relationships and metadata, including YouTube Music radio, MusicBrainz, ListenBrainz, Wikidata and iTunes where available.
- Bounded requests, per-seed caching, relevance and diversity checks, and graceful fallback when external services are unavailable.

### Native audio & video playback

- Persistent mini-player and a full Now Playing view with artwork, timeline, volume, track details, source selection, and audio/video modes.
- Select available audio and video formats, bitrates and resolutions dynamically; online source changes and quality switches respect recording identity, timeline compatibility and playback state.
- Native background audio and system media controls, including lock-screen artwork and playback information on supported mobile targets.
- Separate audio and video streams can be played together where compatible. The player does not require FFmpeg as a bundled runtime dependency.
- Staged switching and provider fallback keep a failed alternative from unnecessarily replacing a working session, subject to platform and source availability.

### Queue & contextual radio

- Play next, add to queue, reorder/remove entries, next/previous, shuffle and repeat.
- Starting an individual track from discovery or an artist page activates related-track radio. When fewer than two upcoming tracks remain, TuneHub can append up to five relevant new tracks while preserving manual queue choices.
- Playing a library collection, album, personal playlist or an artist's **Play all** action keeps that collection's queue closed; recommendations do not unexpectedly take over.
- Queue suggestions carry artwork, avoid repeats, use available recording identities, and do not fabricate tracks when candidate quality is insufficient.

### Personal library & offline listening

- Save tracks and albums, follow artists, create and reorder personal playlists, set custom covers and generate playlist artwork from existing tracks.
- Add music by a supported provider link or import local audio files with embedded metadata and artwork.
- Attach a local file to an existing online recording without losing its online sources or artwork. Multiple local audio/video quality attachments can coexist under **On this device**.
- Download authorized direct media links, including supported complete, clear HLS playlists; the quality's available extracted address can be prefilled in the editable download dialog. Live/encrypted streams and unsupported media are rejected.
- A download manager supports up to three concurrent transfers, per-item progress, cancellation, retry and recoverable completed transfers. Transfers and offline storage are available in one Library entry.
- Manage individual offline versions and reclaim storage without removing the online recording. Shared files are protected while referenced; deletion of a playing file requires confirmation to stop playback.
- Clear video-only files can play independently or with a compatible local audio attachment from the same recording, without re-encoding.

### Interface, preferences & privacy

- Adaptive desktop/mobile interface, light and dark appearance, English and Persian localization including RTL, and accessibility-aware text sizing.
- Local collection, listening history, provider preferences and playback settings; no mandatory account sync.
- Personal data is separate from disposable metadata and artwork caches. Provider settings and privacy controls are respected when discovering and recommending music.
- Sanitized error reporting, explicit retry states, protected session-only media credentials, and bounded resource usage.

## Music sources

| Provider | Discovery and metadata | Playback |
| --- | --- | --- |
| YouTube Music | Tracks, artists, albums, catalogs and public radio relationships | Eligible audio/video formats |
| YouTube | Videos, channels, artist catalogs and supported playlists | Eligible audio/video formats |
| SoundCloud | Tracks, profiles and sets | Eligible public audio |
| Spotify | Track, artist and album metadata and source matching | **Metadata only**; no native Spotify streaming |
| Local files | Imported tags, artwork and attached qualities | On-device audio and supported video |

Additional public data sources enrich recommendations and charts; they are not additional streaming providers. TuneHub uses unofficial public provider interfaces where applicable. Results depend on network access, region, provider changes and actual media availability. Not all recordings or editions can be matched or played. An identified source is not a guarantee of a usable stream.

## Architecture

TuneHub is a feature-first modular monolith. The pure Dart core handles domain models, identity, discovery, catalogs, provider orchestration and recommendation ranking independently of Flutter. The Flutter app uses Riverpod for dependency injection and application state, with native playback and extraction runtimes isolated behind explicit interfaces.

```mermaid
flowchart TD
    UI["Flutter UI · Riverpod"] --> A["Feature controllers"]
    A --> C["Pure Dart core · discovery & identity"]
    C --> P["Provider adapters · public metadata"]
    C --> R["Recommendation & chart services"]
    A --> Q["Queue · library · local storage"]
    A --> E["Managed media extraction"]
    E --> M["Native media playback · media_kit"]
    Q --> M
```

| Layer | Responsibilities |
| --- | --- |
| [`lib/`](lib/) | `tunehub_core`: domain, application orchestration, infrastructure, caches and public APIs |
| [`app/`](app/) | `tunehub_app`: Flutter UI, feature controllers, storage, queue, playback, localization and native hosts |
| [`packages/tunehub_ytdlp/`](packages/tunehub_ytdlp/) | Managed extraction runtime, pinned components, preparation, verification and release tools |
| [`bin/`](bin/), [`example/`](example/) | Core CLI utilities and Dart API examples |
| [`test/`](test/), [`app/test/`](app/test/), [`app/integration_test/`](app/integration_test/) | Core, widget, regression and platform integration tests |
| [`docs/`](docs/) | Architecture contracts, milestone specifications, build runbook and verification evidence |

### Playback and managed extraction

TuneHub uses `media_kit` for native media playback and `audio_service` / `audio_session` for mobile playback integration. Its managed extraction package uses pinned yt-dlp components rather than requiring the user to install a system extractor.

| Target | Extraction/runtime approach |
| --- | --- |
| macOS, Linux, Windows | Managed desktop yt-dlp and Deno components |
| Android | Embedded CPython and V8 in a private extraction process |
| iOS | Embedded CPython and OS WebKit/JavaScriptCore workers |

The private HTTP relay handles stream context and local offline HLS playback. Runtime updates are subject to platform-specific signature verification, compatibility checks and rollback rules. Standalone Android and eligible desktop builds have a managed signed engine-update channel; store and iOS builds update through signed app releases. No DRM or access-control bypass is supported.

See [Architecture overview](docs/architecture/OVERVIEW.md), [Media extraction](docs/architecture/MEDIA-EXTRACTION.md) and [Engine updates](docs/architecture/ENGINE-UPDATES.md) for the detailed contracts.

## Getting started

### Requirements

- Git, Flutter with Dart satisfying the app's **Dart 3.11+ (pre-4.0)** constraint, and Python 3 for runtime preparation.
- The native development toolchain for your target: Xcode for macOS/iOS, Android SDK and the specified NDK for Android, Linux or Windows Flutter desktop tooling as appropriate.
- Network access to official pinned runtime downloads and sufficient local storage.

```sh
git clone https://github.com/blueboy-tm/tunehub.git
cd tunehub

dart pub get
(cd app && flutter pub get && flutter gen-l10n)
```

Use the committed dependency constraints and lockfiles. The [build, update and release guide](docs/BUILD-AND-UPDATE.md) is the authoritative fresh-checkout procedure, including runtime preparation and native signing.

### Explore the Dart core

```sh
dart run bin/search.dart "Reza Pishro"
```

Additional CLI entry points cover details, catalogs and identity inspection under [`bin/`](bin/).

### Run the Flutter app

On the corresponding desktop host:

```sh
cd app
flutter run -d macos       # macOS / Xcode
# flutter run -d linux     # Linux, with libmpv and libepoxy development libraries
# flutter run -d windows   # Windows, with Visual Studio C++ tooling
```

For normal macOS development runs and signed builds, use the [owner-provided desktop updater public key](docs/BUILD-AND-UPDATE.md#owner-provided-desktop-public-verification-key).

For Android, prepare the embedded runtime and build the native bridge according to the [Android build guide](docs/BUILD-AND-UPDATE.md#3-android-prepare-python-and-build-the-native-bridge). The configured ABI targets are arm64-v8a and x86_64, Android API 29+.

For a signed iOS physical-device build, prepare the three pinned runtime components from the repository root:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_python.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ejs.sh

cd app
flutter pub get
flutter gen-l10n
flutter build ios --release
```

Configure signing and provisioning separately. For Android standalone builds, use the owner's trusted public engine key and the `standalone` channel as documented in the [build guide](docs/BUILD-AND-UPDATE.md#standalone-apk-with-signed-engine-updates); the standard store channel is distinct. Do not commit personal signing credentials, generated runtime payloads or local media/cache data.

## Testing

### Deterministic regression suite

From the repository root:

```sh
dart pub get
dart analyze lib bin example test
dart test

(cd app && flutter pub get && flutter gen-l10n && flutter analyze && flutter test)

python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
```

### Web contracts and recommendation diagnostics

Run the focused offline suite to check provider response shapes, parsers, identity, media formats, queue behavior and recommendations without depending on live sites:

```sh
bash app/tool/check_web_contracts.sh
bash app/tool/check_recommendations.sh
```

Live upstream checks are explicit opt-ins, kept separate from deterministic tests. They help distinguish network failures, refused requests, changed upstream schemas and extraction failures:

```sh
bash app/tool/check_web_contracts.sh --live-discovery
bash app/tool/check_web_contracts.sh --live-extraction
bash app/tool/check_web_contracts.sh --live-recommendations
```

The live extraction check requires the verified bundled runtime; see [Web contract diagnostics](docs/goals/09/web-contracts.md) for configuration, limitations and actual results. No personal API keys, downloads or bypasses are required by the live diagnostics. A successful sample is not proof of permanent upstream availability or native device compatibility.

## Release status

**Application preview:** [TuneHub v1.0.0 — downloads and installation guide](https://github.com/blueboy-tm/tunehub/releases/tag/v1.0.0). This pre-release is separate from the automated engine feeds; production release approval remains pending.

| Milestone | Status |
| --- | --- |
| 1–4 · Core, discovery, identity and catalogs | Integrated |
| 5 · Native playback and managed extraction | Integrated |
| 6 · Adaptive UI and intelligent playback | Integrated |
| 7 · Music library, offline media and storage | Integrated |
| 8 · Recommendations, contextual queue and personalized home | Integrated; owner-tested on macOS |
| 9 · Production release | Pending: device matrix, performance, security, localization, distribution and final acceptance |

Native application targets exist for **Android, iOS, macOS, Linux and Windows**. iOS and macOS development builds have been exercised; earlier native checks cover portions of Android and Linux. The whole current feature set and all supported configurations have not yet completed release-device verification. No browser build or universally verified codec/platform support is claimed.

See the [roadmap](docs/ROADMAP.md) and [Goal 9 release gate](docs/goals/09/README.md).

## Documentation

| Guide | What it covers |
| --- | --- |
| [Documentation index](docs/README.md) | Architecture, contracts and historical implementation evidence |
| [Build, update and release](docs/BUILD-AND-UPDATE.md) | Native toolchains, signed runtime management, engine CI and release process |
| [App development](app/README.md) | Flutter setup, native smoke tests and generated localization |
| [Music library and offline qualities](docs/goals/07/README.md) | Local storage, identity, history, playlists and media attachments |
| [Recommendation & autoplay](docs/goals/08/README.md) | Candidate sources, ranking, queue rules, home shelves and validation |
| [Web contract diagnostics](docs/goals/09/web-contracts.md) | Regression and opt-in live provider tests |
| [Release checklist](docs/goals/09/README.md) | Production validation gates, existing evidence and remaining work |

## Responsible use & distribution

TuneHub is a music discovery and playback client, not a content hosting service. Only use sources and local downloads you are authorized to access, copy and play. Provider availability and terms may change; third-party catalog data, artwork, trademarks and content remain subject to their respective rights. TuneHub does not bypass DRM, authentication or access controls.

No TuneHub project license has been selected yet. Third-party dependencies and bundled assets have their own license terms. License selection, provider terms, branding, app signing and distribution obligations remain part of the production release review.

---

<p align="center"><strong>TuneHub</strong> · Many sources. One sound.</p>
