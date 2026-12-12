# TuneHub architecture — Goal 4.3

Status: refactoring candidate; final host verification and historical regression
test commit are required before merging PR #1 or starting Goal 5.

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
  its own state machine and lifecycle; future library data must be independent of
  disposable metadata and artwork caches.

## Verification and release gate

Host verification at `af12a91`: both analyzers clean, 127 core tests (including
restored historical tests in the owner's local working tree), 22 Flutter tests,
149 total. Those restored tests and regenerated app/pubspec.lock must still be
committed. Earlier manual smoke passed after the initial migration, not after
all subsequent commits.

The following candidate changes await host execution: remaining UI/session
boundaries, core shared predicates/errors, settings storage, history projection,
and restored historical Flutter tests. Historical Flutter offline suite has been
prepared from the private archive; native/live integration tests remain outside
this candidate's executed evidence.

Before merge:
1. Restore and commit the sanitized historical core and Flutter tests/fixtures
   and regenerated app/pubspec.lock; inspect git status and diff.
2. Run root `dart analyze lib bin example test` and `dart test`;
   app `flutter analyze` and `flutter test`. Resolve all failures.
3. Build/run Linux release and build Android debug. Smoke search, detail,
   provider disable/re-enable, Load More, gallery, history, cache clear, RTL,
   restart and pending-request policy changes. Compare to the known baseline.
4. Review the PR diff and record final test/build counts before marking ready.

No new playback, Library or Recommendation functionality is included in Goal 4.3.
