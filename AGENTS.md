# TuneHub — engineering guidance

## Work order

- Read [docs/README.md](docs/README.md), [docs/ROADMAP.md](docs/ROADMAP.md)
  and the selected goal's specification before editing. Goals 1–5 are merged;
  Goal 6 is owner accepted. Goal 7 is active; follow its numbered specifications.
  Do not start unrelated goals or claim production readiness.
- Follow [architecture](docs/architecture/OVERVIEW.md) and the active technical
  contracts. Historical reports are evidence, not current implementation instructions.
- One bounded task/PR at a time. Inspect existing code/tests before designing;
  reuse existing services. Keep changes focused, avoid opportunistic refactors.
  Follow [visual direction](docs/design/visual-direction.md) and [asset contract](docs/design/assets.md). Do not copy the reference dashboard; use approved UX goals and local shared branding components. Review material visual decisions with the owner.
- Record exact scope, files changed, checks run, counts, device/build evidence,
  remaining limitations and next task. Update goal status only with evidence.
  Stop on failed required tests. No push, merge, deploy or release outside owner approval.

## Non-negotiable invariants

- Pure Dart core independent of Flutter/Riverpod. Feature-first controllers own
  feature state and expose read-only state; widgets do not call adapters directly.
  Keep public exports stable and dependencies explicit. Do not expand the legacy
  Discovery coordinator into a player, library or recommendation service.
- Identity first: corroborate exact provider pages and native IDs, fetch direct
  catalogs, preserve ISRC conflicts, editions, artist credits and provenance.
  Never merge by name/artwork alone. Possible Sources remain explicit choices;
  never silently substitute a different or unverified recording outside automatic
  queue recovery. Owner-approved queue exception: after eligible verified links
  fail, try eligible Possible Sources as distinct unverified playback requests,
  retaining original queue identity and never promoting candidates to verified
  links. Skip exhausted occurrences; explicit manual selection remains unchanged.
- Spotify is metadata only. YM/Y/SC playback only through eligible sources.
  Zero new operations for disabled providers, recheck policy/generation on
  publication, preserve bounded request budgets, progressive loading and stable
  pagination. No DRM, credential acquisition or access-control bypass.
- Playback First: foreground user requests outrank optional work. Preserve
  active session on failed staged switches. Do not create competing players
  except bounded staged candidates; cancel/dispose stale work safely.
- No raw signed URLs/cookies/credentials/payloads in logs or persistent user
  data. Preserve relay TLS, scoped headers/cookies, signed manifests, leases,
  rollback, anti-replay and mobile runtime boundaries. Do not weaken checks to
  make tests pass.
- All new user-visible strings use Flutter generated localization after task 6.1A; no new inline bilingual helpers, concatenated translated sentences or hardcoded locale lists. Sorting follows task 6.3A: local view projection, stable IDs/anchors, honest metadata and no added network calls.
- Artwork roles and entity association stay accurate; distinguish source,
  decode and display dimensions. Reuse validated cache. Personal library data
  stays separate from disposable caches. Preserve localization and RTL.
- No mandatory backend, user account or personal API credentials. Keep secrets,
  generated logs, response captures and build outputs out of Git.

## Verification

Run scoped regression tests and analysis for changed layers; root Dart and
app Flutter analysis/tests separately. Add sanitized offline fixtures for
new behaviors. Run relevant Python runtime regressions when changing tooling.
Native/mobile audio, codec, lifecycle, update and performance claims require
native smoke tests; report untested platforms explicitly. Do not mistake
skipped tests, source-wiring CI, simulated playback or historical evidence
for real-device verification.
