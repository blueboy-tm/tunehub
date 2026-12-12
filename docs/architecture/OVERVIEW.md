# TuneHub architecture — Goal 4.3

Status: migration in progress; not yet approved for the playback milestone.

## Boundaries

- Root package: pure Dart music discovery. Public entry points remain tunehub_core.dart and identity_file_store.dart.
- Domain: music models, matching, artwork ranking and pagination values. Application: search, identity, catalog and detail orchestration. Infrastructure: provider adapters, caches and request telemetry. Existing domain/infrastructure coupling is retained where changing it would risk identity or pagination behavior; future extraction should introduce narrowly scoped ports, not duplicated models.
- Flutter: app/ composition root and router; core/ infrastructure and policy; shared/ UI primitives; features/ capability-owned application, domain, data and presentation code.
- Riverpod is restricted to Flutter application/presentation. The session provider injects one restored Discovery instance; preferences, search, provider policy and route-scoped detail state have dedicated Notifier controllers. No code generation or global service locator.
- Feature pages are independent libraries. A routing contract implemented by the composition root prevents shared widgets from importing detail pages and removes the former screens.dart part library.
- Row reconciliation, provider selection, canonical projection and identity index, persistent cache maintenance, diagnostics and storage serialization have independent testable units. CanonicalRepository owns verified URL relationships and exact-page artwork; CacheStorageService owns scoped persistent cache maintenance. Session coordination still owns cancellation and generation ordering. The detail registry, pagination bounds and cache maintenance queue are independent units. Route-scoped Riverpod controllers observe session-owned entries rather than owning provider requests. DetailEntry is an independent library that receives an explicit DetailSession contract; only the canonical and runtime cache extensions remain parts of Discovery. Per-entry cache invalidation is owned by DetailEntry. StorageScreen uses an injected cache application controller and reactive cache limits. Do not copy that coordination into new features.
- Existing storage keys, preferences, cache schemas, provider settings, UI behavior and public core API are intended to remain unchanged. Runtime parity must be tested.
- No empty future-feature directories or new playback, library, playlist or recommendation implementation.

## Dependency rules

Presentation -> application controllers -> domain/services -> injected infrastructure adapters. New feature controllers must not import another feature's presentation. No Flutter/Riverpod in pure Dart core or feature domain. Composition root owns lifecycle and routing. Cache and user-owned data are distinct. Existing legacy dependencies are explicit migration exceptions, not examples for new code.

## Remaining work before Goal 5

1. Restore the remaining historical offline regression tests from the private Goal 4.2.1 backup, adapting imports; avoid raw response captures and secrets.
2. Run both analyzers, offline tests, native Linux smoke and Android build; regenerate app/pubspec.lock after resolving Riverpod. Review dependency changes.
3. Complete runtime cache/session coordination and settings persistence separation from Discovery; preserve cancellation, generation guards, ordering and exact provider identity.
4. Verify shared artwork/item action adapters and finish remaining session-specific presentation dependencies. Add state/lifecycle and provider-policy tests where necessary.
5. Remove transitional adapters only after parity; compare cold/warm search, catalog pagination, artwork and disabled-provider behavior against the existing baseline.

## Verification commands

Root: dart pub get; dart analyze lib bin example test; dart test.
App: flutter pub get; flutter analyze; flutter test; flutter run -d linux --release.
Regenerate and commit the Flutter lockfile with the host SDK. Do not mark this migration verified until those commands and native smoke tests pass.

## Baseline verification

- User verified `e36d335`: core and Flutter analyzers clean, 1 core and 5 Flutter tests passed; manual runtime smoke successful.
- User verified `fb5d811`: both analyzers clean, 1 core and 9 Flutter tests passed.
- Subsequent canonical repository and persistent cache service extraction adds three offline tests; execution pending. The host-generated app/pubspec.lock still needs to be committed by the owner.

- User verified `7f2c93d`: both analyzers clean, 1 core and 12 Flutter tests passed. The following detail-state, registry, catalog limits and maintenance-queue changes are awaiting host verification.

- User verified `cd98fbc`: both analyzers clean, 1 core and 18 Flutter tests passed. The DetailSession boundary, per-entry invalidation and cache page controller changes require host verification.

- User verified 20 Flutter tests after fix `a176ca2`; core previously passed at `46b89e3`. Shared artwork access and item commands are now injected; host checks pending.
