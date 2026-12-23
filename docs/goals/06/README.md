# Goal 6 — Production UI, UX & Intelligent Playback

Status: **integrated and owner-accepted** (December 16, 2026). Native release
verification and additional localization remain Goal 9. The specifications and
original checkpoint ledger below are retained as historical acceptance records.
The owner-supplied visual mood is documented in [visual direction](../../design/visual-direction.md)
and [assets](../../design/assets.md); the current UI also includes subsequent
[Goal 7](../07/README.md) and [Goal 8](../08/README.md) refinements.

## Product principles

- Playback First: react immediately, prioritize the user's current action.
- Maximum control, minimum complexity: music first; source, quality and mode
  obvious and reachable. Technical details available on demand.
- Progressive Everything: useful cached/partial data immediately, stable
  identities, no unexpected scroll jumps or late results overwriting selection.
- Graceful Recovery: retain working playback, actionable errors, bounded retry.
- Identity Integrity: exact recording proof separate from media availability;
  no automatic promotion of Possible Sources or Spotify playback.
- Continuous Experience: a single session across screens, system media
  controls and background; audio continues in Video mode on mobile.
- Artwork-first, adaptive, accessible, resource-based multilingual localization including RTL; follow the visual-direction and asset contracts.
- Performance by design: bounded concurrency/caches, no unnecessary native
  player creation, no expensive animation/decoder activity in background.

## Historical task order and completion ledger

Implementation rows start Planned. Update evidence and status only after completing
that task; a prepared patch is not a verified result. Subtasks may have
separate PRs. Dependencies are explicit; do not implement future features
merely to make a mockup look complete.

| ID | Task | Depends on | Status |
| --- | --- | --- | --- |
| 6.1 | [UX contracts and visual direction](6.1-ux-contracts.md) | Goal 5 | Complete — documentation and initial asset baseline; implementation review in 6.2+ |
| 6.1A | [Official Flutter localization foundation](6.1A-localization.md) | 6.1 UX contracts; independent of visual reference | In progress — 6.1A.1 merged; 6.1A.2 draft PR #14, host verification pending; 6.1A.3 deferred to Goal 9 by owner |
| 6.2 | [Design system and responsive shell](6.2-shell-design-system.md) | 6.1 visual approval, 6.1A.1–2 | Candidate — owner reported 255 passed, 2 skipped, 0 failed after icon fix; analyzer/lockfile/native visual review pending |
| 6.3 | [Stable progressive loading](6.3-progressive-loading.md) | 6.2 | Candidate — owner reported 259 passed, 2 skipped, zero failed after fixture fixes; analyzer/native review pending |
| 6.3A | [Shared sorting and view ordering](6.3A-sorting.md) | 6.3 | Candidate — owner reported 269 passed, 2 skipped, zero failed; warning correction rerun and root Dart checks pending |
| 6.4 | [Home, search and common actions](6.4-home-search.md) | 6.3A | Candidate — owner reports passing tests; analyzer correction rerun/counts/native review pending |
| 6.5 | [Artist, album and track details](6.5-details.md) | 6.3A, 6.4 | Candidate — owner approved proceeding; exact analyzer/test counts and native evidence not supplied |
| 6.6 | [Playback-driven source discovery](6.6-source-discovery.md) | 6.3, 6.5 | Candidate — independent progressive source intent; host verification pending |
| 6.7 | [Playable source switching and recovery](6.7-source-switching.md) | 6.6 | Candidate — owner confirmed correction OK; full analyzer/test counts and native verification not supplied |
| 6.8 | [Device-aware quality and video background](6.8-quality-video.md) | 6.7 | Candidate — device profiles, persistent preference and same-session video lifecycle; host verification pending |
| 6.9 | [Mini Player, Now Playing and source picker](6.9-player-ui.md) | 6.2, 6.6–6.8 | Candidate — adaptive player and live sheets; host verification pending |
| 6.10 | [Settings, storage and engine UX](6.10-settings.md) | 6.2, 6.8 | Integrated candidate from `fac56b5`. Settings regressions passed in the 6.11 run. |
| 6.11 | [Polish, accessibility and native verification](6.11-verification.md) | 6.1A.1–2, 6.2–6.10 | Polished and reviewed locally. Dart 165 passed. Flutter 310 passed, 2 skipped. macOS fixture smoke passed and unsigned iOS Debug built. Physical-device and owner visual acceptance pending. |

Rows 6.1A–6.9 record the original branch checkpoints. The 6.11 result covers
the integrated candidate at that time, including English/Persian resource generation,
analysis and regression tests across the stack.

Owner decision (December 15, 2026): do not add additional ARB locale files
until the final project stage. Keep English/Persian complete for all new
work, and complete deferred 6.1A.3 before Goal 9 release acceptance. This
changes sequencing, not the release localization requirement.

## Existing implementation entry points

These are inspection anchors, not a predetermined file-change list:
app/lib/app (bootstrap, router, composition); app/lib/shared (navigation,
localization, components); features/search, discovery, artwork, history,
cache, settings, playback, media_extraction, diagnostics; pure Dart
lib/src/domain and application identity/catalog rules. Existing
PlaybackController, playback_selection, media_kit_playback,
PlaybackHttpSession, background_playback, background_artwork, DetailEntry,
DetailRegistry, CanonicalRepository/Projector and ProviderSelection are
contracts to reuse, not rewrite from scratch. Inspect actual paths.

## Definition of done

All required tasks complete with regression evidence; responsive UI in
light/dark and the current complete en/fa locales (including Persian RTL); no fake controls or fictional content;
stable progressive results including artist filtering and sorting; generated ARB localization with migration and completeness tests; explicit playable
source selection with independent availability states; background discovery
does not delay first playback; switching/recovery preserves session and
identity; real-device audio/video lifecycle verified. User approves visual
and interaction direction. Release-specific remaining limitations go to
Goal 9; deferred additional locales and associated native/RTL review are an
explicit Goal 9 pre-release gate. Do not claim native validation from unit tests.

Proposals requiring separate scope approval: Sleep Timer, session restore
(last track/position without auto-playing), PiP, additional quality preference
persistence beyond specified settings, haptics and sharing integrations.
They may be accepted as small follow-up tasks; do not make Goal 6 depend on
unapproved scope. Favorites/playlists/listening history are Goal 7; queue,
next/previous, shuffle/repeat, radio, autoplay and prefetch are Goal 8.
