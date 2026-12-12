# TuneHub architecture — Goal 4.3

Status: migration in progress; not yet approved for the playback milestone.

## Boundaries

- Root package: pure Dart music discovery. Public entry points remain tunehub_core.dart and identity_file_store.dart.
- Domain: music models, matching, artwork ranking and pagination values. Application: search, identity, catalog and detail orchestration. Infrastructure: provider adapters, caches and request telemetry. Existing domain/infrastructure coupling is retained where changing it would risk identity or pagination behavior; future extraction should introduce narrowly scoped ports, not duplicated models.
- Flutter: app/ composition root and router; core/ infrastructure and policy; shared/ UI primitives; features/ capability-owned application, domain, data and presentation code.
- Riverpod is restricted to Flutter application/presentation. The session provider injects one restored Discovery instance; preferences and search have dedicated Notifier controllers. No code generation or global service locator.
- Feature pages are independent libraries. A routing contract implemented by the composition root prevents shared widgets from importing detail pages and removes the former screens.dart part library.
- Row reconciliation, cache selection/projection, diagnostics and storage serialization have independent testable units. Discovery, DetailEntry and canonical/cache extensions still share a transitional Dart library for transaction/generation safety. Do not copy that coordination into new features.
- Existing storage keys, preferences, cache schemas, provider settings, UI behavior and public core API are intended to remain unchanged. Runtime parity must be tested.
- No empty future-feature directories or new playback, library, playlist or recommendation implementation.

## Dependency rules

Presentation -> application controllers -> domain/services -> injected infrastructure adapters. New feature controllers must not import another feature's presentation. No Flutter/Riverpod in pure Dart core or feature domain. Composition root owns lifecycle and routing. Cache and user-owned data are distinct. Existing legacy dependencies are explicit migration exceptions, not examples for new code.

## Remaining work before Goal 5

1. Restore the remaining historical offline regression tests from the private Goal 4.2.1 backup, adapting imports; avoid raw response captures and secrets.
2. Run both analyzers, offline tests, native Linux smoke and Android build; regenerate app/pubspec.lock after resolving Riverpod. Review dependency changes.
3. Extract independent canonical entity repository, cache maintenance, detail/catalog coordination and settings persistence from Discovery; preserve cancellation, generation guards, ordering and exact provider identity.
4. Migrate detail, cache, provider policy and settings views away from the legacy shared notifier. Add state/lifecycle and provider-policy tests for each.
5. Remove transitional adapters only after parity; compare cold/warm search, catalog pagination, artwork and disabled-provider behavior against the existing baseline.

## Verification commands

Root: dart pub get; dart analyze lib bin example test; dart test.
App: flutter pub get; flutter analyze; flutter test; flutter run -d linux --release.
Regenerate and commit the Flutter lockfile with the host SDK. Do not mark this migration verified until those commands and native smoke tests pass.
