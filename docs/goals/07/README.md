# Goal 7 — Music Library

Status: **integrated in master**. Owner tested the local media and library
features on iPhone and the UI on macOS; detailed per-scenario native evidence
remains a Goal 9 release gate. The feature commits include `c1e7cd8`
(offline qualities/download/storage) and `7dfe243` (UI cleanup).
The ledger below preserves original development checkpoints, not current
pending implementation tasks.

## Current scope

- Saved tracks, albums, followed artists, personal playlists and covers; local
  query/sort, real listening history and independent durable data.
- Supported links, local audio import, multiple exact-recording attachments,
  authorized direct and finite clear HLS downloads, concurrent transfers,
  companion audio/video and reference-safe physical deletion.
- Unified Transfers/Offline storage, consolidated history navigation and Add
  menu, accessible row layouts and stable player geometry.
- Collection playback is closed; individual discovery picks start contextual
  radio under [Goal 8](../08/README.md).
- [Current playback and offline contracts](../../architecture/PLAYBACK.md)
  supersede the original Goal 7 candidate restrictions.

Follow the existing [outline](../07-09.md#goal-7--music-library). Reuse the
Goal 6 design system, generated en/fa resources and strict identity contracts.

| Task | Scope | Status |
| --- | --- | --- |
| 7.1A | [Durable store and explicit references](7.1A-library-storage.md) | Owner reports 4 scoped tests passed; analyzer/native evidence pending |
| 7.1B | Durable verified identity reconciliation and provider policy | Owner reports 12 total scoped library tests passed; analyzer/native evidence pending |
| 7.2 | [Favorites, saved albums and followed artists](7.2-saved-items.md) | Owner reports 18 total scoped library tests passed; native evidence pending |
| 7.3 | [Personal playlists, including custom covers](7.3-playlists.md) | Owner reports 29 total scoped tests passed; native picker evidence pending |
| 7.4 | [Actual listening history](7.4-listening-history.md) | Owner reports clean analyzer and 9 scoped history tests after fix; full rerun pending |
| 7.5 | [Library UI, search/filter/sort and custom track/album covers](7.5-library-ui.md) | Candidate; verification pending |
| 7.5B | [Collection-aware queue](7.5B-collection-queue.md) | Owner-approved scope, refined in 7.5C |
| 7.5C | [Music-first Library and contextual actions](7.5C-music-first-library.md) | Implemented candidate, owner and native checks pending |
| 7.5D | [Offline quality attachments and download manager](7.5D-offline-quality-attachments.md) | Integrated; owner-tested on iPhone, full device matrix remains Gate 9 |
| 7.5E | [UI/UX audit](7.5E-uiux-audit.md) | Findings addressed in integrated UI cleanup; historical report retained |
| 7.6 | Verification and owner acceptance | Feature integrated; release device matrix pending Goal 9 |

7.5B brings basic contextual queue playback into Goal 7 with owner approval.
Recommendation and contextual radio were subsequently integrated in Goal 8. Native remote next/previous commands and a complete native lifecycle audit remain separate release checks.
