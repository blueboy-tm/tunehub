# Playback, queue and offline media — current contracts

Status: Goals 5–8 integrated (2026-12-23). This is the current application
reference; [Goal 5's baseline](PLAYBACK-V1.md) is preserved for historical
regression context. The source and tests are authoritative for exact
implementation details. Full physical-device verification is [Goal 9](../goals/09/README.md).

## Ownership and entry points

| Component | Responsibility |
| --- | --- |
| [PlaybackController](../../app/lib/features/playback/application/playback_controller.dart) | Session generation, extraction, readiness, staged replacements, queue handoff and lifecycle |
| [Music queue](../../app/lib/features/playback/application/music_queue.dart) | Entry identity, explicit order, manual mutations and contextual radio |
| [MediaKit playback](../../app/lib/features/playback/data/media_kit_playback.dart) | Native audio/video, rendering and supported split audio/video |
| [Online relay](../../app/lib/features/playback/data/playback_http_session.dart) and [local relay](../../app/lib/features/playback/data/local_playback_http_session.dart) | Private playback stream context and app-owned offline files/HLS |
| [Background playback](../../app/lib/features/playback/application/background_playback.dart) | Same native session, system metadata and transport controls |
| [Related tracks](../../app/lib/features/recommendations/application/related_tracks.dart) | Related candidate admission, ranking and bounded replenishment |
| [Download manager](../../app/lib/features/library/application/download_manager.dart) | Application-scoped transfers, retry/cancel and ordered publication |
| [Local track store](../../app/lib/features/library/data/local_track_store.dart) | Content-addressed storage, metadata, referenced assets and safe reclamation |

## Source identity, selection and recovery

- Verified recording links and explicit provider priority drive ordinary
  playback. Spotify supplies metadata, not a native stream. A possible
  source is visually distinguished and never silently promoted to a verified
  canonical identity; the bounded queue-only fallback for possible sources
  is governed by the existing policy.
- Source and quality variants belong to the exact active request. Session
  generations reject stale extraction, resolve and artwork work after
  navigation or a replacement.
- The player stages eligible replacements before retiring the prior working
  session where possible. Timeline alignment protects against switching into a
  different-length recording; explicit restart is an alternative to
  misalignment. Failed manual switches preserve working playback.
- An initial rejected direct signed media URL may get a bounded fresh
  extraction only in the documented eligible expiration/direct-media case.
  Extractor-level access refusal, authentication challenge, generic unknown
  denial and later stream errors are not permission to bypass restrictions.
  Existing next-source recovery remains separate.
- Session-owned URLs and allowed headers are transient; native players get
  opaque local endpoints. Online relay destination, TLS, redirect, credential
  and cookie-origin policy must not be weakened. Local relay serves only
  authorized app-owned content. No DRM or access-control bypass.

## Queue and recommendation behavior

| Playback origin | Queue behavior |
| --- | --- |
| Single discovery/Search/Artist/Home track selection | Related-track radio; replenish near queue end |
| Library or personal playlist | Closed collection, no automatic external suggestions |
| Artist Play All or album playback | Closed ordered playable collection |

Queue entries carry stable occurrence identity, with add/play next/removal/
reorder, previous/next, repeat and shuffle. Browsing sort does not silently
rewrite stored collection order. Manual entries are preserved ahead of
automatic recommendations. Radio requests up to five suggestions when fewer
than two upcoming tracks remain; the current context, provider policy,
already played entries, duplicates and eligibility are considered. Switching
to a closed collection cancels/invalidates stale radio results. Exhausted,
unavailable or low-confidence candidates can result in no further tracks.

The recommendation engine uses actual public relationships, not hardcoded
artist names or synthetic recommendations. Track and artist artwork stay
anchored to their own source identity. See [Goal 8](../goals/08/README.md) for
candidate pools, ranking, Home shelves, caching and live-test limitations.

## Offline media and transfers

- User-controlled imports and downloads are for media the user is authorized
  to store. Existing resolved variant URLs may prefill the editable direct
  link dialog; confirmation starts a transfer. No URL or credential is
  persisted as an offline quality identifier.
- Each attachment has an exact recording/provider/mode/quality binding.
  The local file remains independent of online resolution and retains
  artwork/metadata fallback where appropriate. An unverified active provider
  page may be stored as its own independent entry, not as proof of the
  original recording.
- Download jobs are application-scoped (three active transfers, 24 nonterminal
  jobs total), with progress, cancellation, error classification, retry and
  serialized publication. Recoverable downloaded files can retry the
  collection save without downloading again. Clearing finished history
  preserves recoverable jobs; transfer history is not media deletion.
- Content-based media validation accepts recognized full clear media despite
  unusual filename or MIME hints. Finite clear HLS supports eligible TS,
  fragmented MP4, AAC, maps and byte-range segments, plus supported separate
  audio/video renditions. Local sanitized playlists and chunks are stored
  together. Live/encrypted HLS, incomplete media, invalid response structure,
  incompatible content and unsafe destinations are rejected.
- Independent clear video-only files are valid. A compatible downloaded
  companion audio slot must belong to the exact corroborated recording,
  have a known compatible duration and satisfy page/identity checks.
  Playback may use two independent local sessions without remuxing or
  transcoding. Missing/incompatible audio leaves the video silent.
- Storage inventory shows actual app-owned media and ownership. Removing one
  version preserves independent online and local references. Shared files are
  unlinked only when no owner, active/staged player or transfer reservation
  still needs them. An active playing file requires explicit Stop and delete.
- Transfers continue across in-app navigation, not necessarily OS suspension
  or process termination. Cross-process queued job persistence and resumable
  byte-range pause are not promised.

See [offline attachment development and verification](../goals/07/7.5D-offline-quality-attachments.md)
for format admission, exact storage semantics, and historical tests.

## Mobile lifecycle and delivery boundaries

One session drives app playback and mobile system play/pause/seek/stop,
including current artwork. A bounded iOS startup window is best effort, not
guaranteed execution while locked. Native next/previous commands are not
exposed by the current background handler; in-app queue navigation exists.
See [mobile background audio](MOBILE-BACKGROUND-AUDIO.md). Native background
video continuity, all codecs, long-running queues and cold-start lock
behavior require actual device testing.

## Verify changes

- Root Dart/app regression suites and analyzers; focus on playback, media
  extraction, queue, offline attachments/HLS, download manager, background
  artwork and provider policy.
- [Web contract diagnostics](../goals/09/web-contracts.md) for offline
  fixtures and explicit live discovery/extraction/recommendation checks.
- Signed native device smoke for source/quality switching, actual audio/video,
  airplane-mode local media, shared-file deletion, queue handoff, screen lock,
  interruption, artwork, unavailable sources and stale async results.
- Record actual platform, version, revision, fixture and observed outcome.
  A successful build or simulated test is not proof of native decoding.
