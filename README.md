# TuneHub

**Many sources. One sound.**

TuneHub is a native Dart and Flutter project for unified music discovery across YouTube Music, YouTube, Spotify and SoundCloud. It aggregates public music metadata and direct provider links, resolves artist, release and track identities, and progressively reconciles matching results. It does not require a user account, personal API key or mandatory backend.

## Current features

- Progressive multi-provider search, relevance ranking and verified identity reconciliation.
- Artist catalogs, release tracklists, recording details, and cross-provider links.
- Provider settings, bounded pagination, persistent metadata caches and cache controls.
- Context-aware artwork selection, quality upgrades and an artist image gallery.
- Native Flutter test interface with light/dark themes and Persian/English support.

Playback, recommendations, personal playlists and production UI design are future work. Provider adapters use unofficial public interfaces that can change or become unavailable. Results may be partial; missing data does not prove absence.

## Repository layout

```text
tunehub/
  lib/       Pure Dart engine (tunehub_core)
  app/       Native Flutter application (tunehub_app)
  bin/       Command-line discovery tools
  example/   Dart API examples
  AGENTS.md  Development guidance
```

## Getting started

Install Dart and Flutter with the native host toolchain. The preceding development baseline used Dart 3.13.5 and Flutter 3.47.7; the current manifests retain their existing SDK constraints and dependency versions.

From the repository root:

```sh
dart pub get
dart analyze lib bin example
dart run bin/search.dart "Reza Pishro"
```

To run the Flutter application on Linux:

```sh
cd app
flutter pub get
flutter analyze
flutter run -d linux
```

Build targets include Android, iOS, Linux, macOS and Windows, with the relevant host toolchain installed. See [app/README.md](app/README.md).

## Architecture

The core is independent of Flutter. Search produces provider candidates; the identity resolver corroborates exact provider pages; the catalog layer fetches their contents directly and matching preserves verified links and conflicting recording evidence. The application repository applies active provider policies, manages cached state and selects artwork for presentation.

```dart
import 'package:tunehub_core/tunehub_core.dart';
```

Existing Dart public class names (including `UnifiedMusicSearch`) are retained for compatibility. The old package import path has been renamed.

## Development baseline

This clean source distribution is derived from the Goal 4.2.1 artwork-consistency snapshot. Historical test suites, fixtures, benchmark captures, task handoffs and generated reports were omitted from the initial distribution. Restore sanitized regression coverage from the private archive during architecture migration. Native Xcode template test stubs remain because the Xcode targets reference them. The rename and cleanup were statically checked, not compiled or runtime-tested.

The provisional native application identifier is `dev.tunehub.app`. A changed app identifier can create a separate local data directory; previous app settings and caches are not automatically migrated. Branding availability and release signing have not been verified.

No project license has been selected in this distribution. The owner should choose one before public redistribution and review third-party dependency licenses and provider terms.

## Architecture migration

See [Goal 4.3 architecture](docs/architecture/OVERVIEW.md) for current boundaries, verification gates and remaining migration work.
