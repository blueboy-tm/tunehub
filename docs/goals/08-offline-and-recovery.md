# Offline media and queue recovery milestones

- Queue recovery. Persist explicit opt-in, exhaust verified sources first,
  label possible playback and bound attempts. Exercise both opt-in states.
- Offline data. Define authorization, stage complete renditions atomically,
  retain independent versions, and support bounded transfers, progress,
  cancellation, retry and deletion. Exercise persistence and failure recovery
  with offline fixtures.
- Offline listening and navigation. Use the same playback controller with a
  file-only native backend. Provide offline browsing, version selection and
  Settings access. Verify loss and restoration through injectable transport
  state, then verify native codecs and real network transitions.
- Now Playing. Surface the saved media catalog and unverified playback,
  and retain the existing queue and audio/video controls. Provider-specific
  version selection uses the authorized catalog. Complete native UX and
  real provider tests after a download authorization adapter is available.

See [the architecture contract](../architecture/OFFLINE-MEDIA.md) for the
current limits and required provider evidence.

## Verification and remaining work

Flutter localization generation and analysis passed. The full Flutter suite
reported 398 passed, 2 platform skips and 0 failures. The macOS Debug build
compiled with existing Swift Package Manager warnings for the media plugins.
Offline fixtures cover
grant refusal, incomplete transfers, cancellation and fresh retry, variant
persistence and deletion, the opt-in queue policy, and navigation restoration
with Settings reachable. The native file-only player and quality swap still
need runtime smoke tests on target devices.

Changed the playback controller, queue and Wave controls, settings storage
and English/Persian resources, app composition and the new offline media
feature. The shipped catalogs do not yet issue download grants. The next
integration requires a provider-specific adapter with a documented grant
and a trusted delivery path for complete audio and video renditions.
