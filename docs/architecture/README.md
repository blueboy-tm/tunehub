# Architecture index

Use the [build, update and release guide](../BUILD-AND-UPDATE.md) for
commands and operational workflows. The following groups describe current
contracts and supporting implementation notes. The committed runtime lock,
scripts and current platform contracts take precedence over older measurements
or phase-specific version examples.

## Core and playback

- [Architecture overview](OVERVIEW.md)
- [Current playback, queue and offline media](PLAYBACK.md)
- [Goal 5 playback baseline (historical)](PLAYBACK-V1.md)
- [Mobile background audio](MOBILE-BACKGROUND-AUDIO.md)
- [Extraction error contract](EXTRACTION-ERRORS.md)

## Android: CPython and V8

### Current contracts
- [Embedded V8 runtime](ANDROID-V8-RUNTIME.md)
- [Private extraction process / IPC](ANDROID-EXTRACTION-PROCESS.md)
- [ABI packaging](ANDROID-ABI-PACKAGING.md)
- [Standalone modular engine](ANDROID-MODULAR-ENGINE.md)
- [Automatic engine updates](ANDROID-AUTOMATIC-UPDATES.md)

### Supporting implementation and smoke notes
These record individual development phases; use the V8 reference for current
pins, procedures and native gates.

- [Python preparation](ANDROID-PYTHON-PREPARATION.md)
- [JNI bridge](ANDROID-PYTHON-JNI.md)
- [Python loader](ANDROID-PYTHON-LOADER.md)
- [HTTPS smoke](ANDROID-PYTHON-HTTPS.md)
- [yt-dlp smoke](ANDROID-YTDLP-SMOKE.md)
- [EJS smoke](ANDROID-EJS-SMOKE.md)
- [Extraction backend](ANDROID-EXTRACTION-BACKEND.md)
- [Extraction benchmark](ANDROID-EXTRACTION-BENCHMARK.md)

## iOS: CPython and system JavaScriptCore

- [Current JSC runtime and TLS](IOS-JSC-RUNTIME.md)
- [Python smoke](IOS-PYTHON-SMOKE.md)
- [yt-dlp smoke](IOS-YTDLP-SMOKE.md)
- [EJS smoke](IOS-EJS-SMOKE.md)
- [Extraction backend phase notes](IOS-EXTRACTION-BACKEND.md)

The older backend notes include pre-migration evidence; repeat native checks
for the current adapter. iOS uses signed application updates only.

## Desktop: Linux, Windows and macOS

- [Media extraction and native build integration](MEDIA-EXTRACTION.md)
- [Signed runtime and trust](DESKTOP-SIGNED-RUNTIME.md)
- [Runtime downloader](DESKTOP-RUNTIME-DOWNLOADER.md)
- [Automatic engine updates](DESKTOP-AUTOMATIC-UPDATES.md)

## Engine lifecycle and release

- [Engine update contract](ENGINE-UPDATES.md)
- [Release pipeline and review gates](ENGINE-RELEASE-PIPELINE.md)
- [Modular engine packaging](MODULAR-ENGINE-PACKAGING.md)

## Historical reports

See the [archive index](../archive/README.md) for QuickJS evaluations,
superseded iOS proposals, pre-migration measurements and the simulator audio
candidate. Their former paths are kept as compatibility notices, not active
contracts.
