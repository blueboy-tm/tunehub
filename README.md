# TuneHub

**Many sources. One sound.**

Native Dart and Flutter music discovery and playback across YouTube Music,
YouTube, SoundCloud and Spotify (metadata only). No mandatory account,
personal API key or backend. Provider adapters use unofficial public interfaces;
availability, identity evidence and catalogs can be incomplete.

## Development status

Goals 1–5 are integrated in master (Goal 5 merge: c3985a1).
- Progressive search, verified cross-provider identity, artist catalogs, release
  tracklists, recording metadata, possible sources, contextual artwork.
- Provider priority and enable/disable policy, bounded caches, recent views,
  English/Persian localization and light/dark themes.
- Native single-track audio/video playback, quality switching, secure HTTP relay,
  mobile background audio and system media controls/artwork.
- Managed extraction: desktop yt-dlp/Deno, Android CPython/V8 in a private
  extraction process, iOS CPython/WebKit workers. Signed desktop and eligible
  standalone Android engine updates; iOS/store builds use signed app releases.

This is a development milestone, not a production release. Playback source
switching, intelligent discovery during playback, production UX, personal
library and recommendations/queue are planned. See [Roadmap](docs/ROADMAP.md).
Do not claim all devices, codecs or distribution paths are verified.

## Repository

- `lib/`: pure Dart `tunehub_core`; public exports remain stable.
- `app/`: Flutter `tunehub_app`, native platform hosts and integration tests.
- `packages/tunehub_ytdlp/`: pinned runtime, preparation, verification and release tooling.
- `bin/`, `example/`, `test/`: CLI, API examples and core tests.
- [AGENTS.md](AGENTS.md): AI/developer working rules.
- [Documentation index](docs/README.md): active contracts, historical evidence and implementation plans.
- [Build, update and release guide](docs/BUILD-AND-UPDATE.md): fresh checkout, native builds and engine publication.

## Getting started

Install Dart/Flutter satisfying the committed SDK constraints and the target
native toolchain. From repository root:

```sh
dart pub get
dart analyze lib bin example test
dart test
dart run bin/search.dart "Reza Pishro"
```

Follow [app/README.md](app/README.md) for Flutter builds, runtime preparation
and native smoke testing. Run offline Python regression tests when changing
runtime or engine workflow code:

```sh
python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
```

## Boundaries and release

Identity evidence, provider policy, TLS, signed runtime trust, sanitized
diagnostics and session-only media credentials are not optional UX trade-offs.
No DRM/access-control bypass or unsupported automatic substitution of recordings.
The provisional app ID is `dev.tunehub.app`; changing it can separate local data.
No project license has been selected. Review branding, signing, upstream
licenses/source obligations and provider terms before public distribution.
