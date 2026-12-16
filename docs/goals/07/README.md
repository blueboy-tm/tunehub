# Goal 7 — Music Library

Owner accepted Goal 6 on December 16, 2026. Remaining release/device checks
belong to the release gate; do not claim native verification without evidence.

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
| 7.6 | Verification and owner acceptance | Planned |

7.5B brings basic contextual queue playback into Goal 7 with owner approval.
Recommendation, radio, prefetch and new system media queue commands remain in Goal 8.
