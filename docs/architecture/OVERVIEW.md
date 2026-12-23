# TuneHub architecture

Status: current development architecture after Goals 1–8 (2026-12-23). See [roadmap](../ROADMAP.md) for the remaining Goal 9 release gate.

## Architecture

TuneHub is a feature-first modular monolith with pragmatic Clean Architecture,
MVVM-style presentation controllers and Riverpod dependency injection.
Pure Dart discovery is independent of Flutter and Riverpod.

- `lib/src/domain`: models, matching, artwork, pagination, shared metadata rules.
- `lib/src/application`: discovery, catalog, identity and detail orchestration.
- `lib/src/infrastructure`: provider adapters, cache implementations and telemetry.
- `lib/src/common`: platform-independent error normalization.
- `app/lib/app`: bootstrap, composition root and injected router.
- `app/lib/core`: storage, provider policy and diagnostic primitives.
- `app/lib/features`: application controllers, data, domain and presentation as needed.
- `app/lib/shared`: reusable UI, localization, theme and navigation.

## Dependency rules

- The public `tunehub_core.dart` and `identity_file_store.dart` entry points stay stable.
  Domain cannot import application or infrastructure. Flutter/Riverpod cannot enter
  the core or feature domain. Identity and catalog consume shared rules without
  importing provider implementations. The engine's default adapter factory and
  existing cache/application type dependencies are intentional compatibility exceptions.
- Pages and shared widgets depend on controllers, view state or narrow capabilities;
  no direct import of concrete Discovery or other feature presentation from controllers.
  The composition root wires one session and router; route-scoped state is disposed
  independently from session-owned caches and in-flight operations.
- CanonicalRepository owns verified identity and direct-page artwork. CanonicalProjector
  filters views according to the current immutable ProviderSelection. Never infer
  identity from name or artwork alone.
- DetailEntry implements detail acquisition against DetailSession capabilities and
  owns per-entry invalidation. DetailRegistry owns entry reuse/eviction.
  CatalogLimits owns pagination bounds. CacheStorageService owns persistent cache
  operations. MaintenanceQueue serializes maintenance. SettingsStorage owns durable
  preferences; cache operations must not touch personal storage.
- Discovery remains a session coordinator for search, provider generation changes,
  identity registration, and atomic cancellation/cache invalidation. Its canonical
  and runtime cache extensions are retained together to preserve these invariants.
  This is a documented pragmatic boundary, not a claim of strictly independent
  domain/application/infrastructure in every legacy path. Do not add playback,
  playlists, recommendations or other unrelated responsibilities to this coordinator.
- New features own their domain/services/controllers and expose explicit interfaces.
  Do not create empty abstractions or duplicate core music models. Playback must own
  its own state machine and lifecycle; durable library data is independent of
  disposable metadata and artwork caches.

## Current feature ownership and data flow

| Feature | Entry points | Contract |
| --- | --- | --- |
| Discovery | `lib/src/application`, `lib/src/infrastructure/providers`, `app/lib/features/discovery` | Provider policy, corroborated recording identity, bounded progressive details and catalogs |
| Local collection | `app/lib/features/library` | Durable Saved Tracks, playlists, custom covers, local-first identity references and independent file ownership |
| Downloads and offline | `library/application/download_manager.dart`, `library/data/local_track_store.dart`, `library/data/offline_hls_download.dart` | Explicit authorized transfer, three concurrent jobs, validated media admission, shared ownership and deletion |
| Listening and browsing history | `app/lib/features/history` | Actual listening events distinct from recent views; personal data is not disposable cache |
| Queue and playback | `playback/application/music_queue.dart`, `playback/application/playback_controller.dart` | Stable queue IDs, contextual closed collection or radio, cancellation and staged switching |
| Recommendations and Home | `recommendations/application`, `lib/src/application/keyless_recommendations.dart`, `lib/src/infrastructure/providers/ym_radio.dart` | Public keyless relationship evidence, ranked candidates, local taste shelves, regional charts, bounded requests |

Feature-relative paths above are under `app/lib/features/` unless otherwise specified.
The application does not upload private listening history to a recommendation
backend. Public selected seed metadata is used for external relationship queries.
Cache invalidation is distinct from clearing personal collection data or deleting
offline assets. See [current playback and offline contracts](PLAYBACK.md),
[Goal 7](../goals/07/README.md) and [Goal 8](../goals/08/README.md).

## Playback and runtime

PlaybackController owns the session state machine, backend lifetime and staged
quality switching. The private HTTP relay owns stream context and restricts
upstream TLS/redirects/cookies. Background audio exposes the same session,
not a second player. See [current playback](PLAYBACK.md) and [mobile audio](MOBILE-BACKGROUND-AUDIO.md).
Runtime provisioning and signed update services remain independent of Discovery.
Android uses a private same-UID extraction process; iOS uses WebKit workers
for JS but CPython remains in the app process. Neither is a complete sandbox.
Read [engine updates](ENGINE-UPDATES.md) before modifying runtime behavior.

## Historical verification

Goal 5 merged via PR #11, c3985a1. Owner's Flutter run on 6b59a88:
238 passed, 2 skipped, zero failures, analyze clean. Final Apple build
configuration commit 6f2ea80 followed that run; it was not independently
rebuilt by the documentation editor. Python regression passed on PR #11.
Native verification records are historical and device-specific. See the
[roadmap](../ROADMAP.md) for remaining development and release gates.
