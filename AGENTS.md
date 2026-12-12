# TuneHub — engineering guidance

- Keep the pure Dart core independent of Flutter. Preserve identity-first discovery: search, corroborate exact provider identities, fetch direct catalogs, reconcile evidence. Do not broaden catalog pagination into repeated artist-name searches.
- Keep YouTube Music, YouTube, Spotify and SoundCloud adapters replaceable. Respect provider access restrictions and rate limits; no bypass of access controls. No mandatory backend or personal credentials. Playback is not implemented yet; introduce it only as a separately scoped, authorized feature.
- Never merge solely by a normalized name. Preserve conflicting ISRCs, distinct editions, verified provenance, artist credits and shared-ID alias distinctions. Prefer precision over unsupported matches.
- Reuse known IDs, complete fresh metadata and artwork. Preserve progressive loading, bounded request budgets, stable pagination, cache invalidation, and zero new operations for disabled providers.
- Keep artwork roles and entity associations accurate. Separate source resolution, decode size and display size; retain higher-quality validated images and deduplicate gallery variants.
- Before changing code, inspect manifests and run analyzers. Restore relevant historical regression tests from the private development archive or add new sanitized tests. Run tests when present and report actual outcomes. Do not claim validation that was not performed.
- Keep user data, secrets, generated logs, response captures and build outputs out of Git. Do not push or deploy without explicit approval. Keep changes focused and document known limitations.

## Architecture rules

- Follow docs/architecture/OVERVIEW.md. New features are feature-first; controllers expose read-only state through Riverpod. Do not extend the legacy Discovery coordinator with new feature responsibilities.
- Domain logic is pure Dart; no Flutter or Riverpod imports in tunehub_core. Keep public exports stable. Use explicit dependencies and test doubles; widgets never call provider adapters directly.
- Personal user data is separate from disposable caches. Preserve existing storage schemas, provider generations, identity precision, artwork and request limits.
- Run scoped Dart analysis and Flutter analysis separately. Add offline regression tests with sanitized fixtures. Do not merge architecture changes without passing checks and reviewing native smoke tests.
