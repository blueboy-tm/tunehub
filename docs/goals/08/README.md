# Goal 8 — Recommendation and autoplay (owner-accepted macOS feature)

Owner decision 2026-12-23: all **new recommendation data services must be free,
public, without an API key or account**. No workaround for authentication,
access refusal, TLS failures or rate limits. Baseline master 7dfe243 (offline
quality and UI commits merged; owner macOS smoke), implementation branch
`feat/recommendation-autoplay` (merged in master `344dacd`, now deleted).
The owner accepted the macOS queue and Home behavior on 2026-12-23. This
closes the feature scope, not production release or cross-platform verification.
Historical probe entries retain their original test and commit/push status.

## Current radio quality decision (2026-12-23)

The owner prioritizes recommendation relevance over queue size. The current
implementation supersedes the genre and unrestricted artist-radio fallback
descriptions in the historical probe sections below. See
[quality admission and benchmark evidence](#radio-quality-admission-and-benchmark-evidence)
for the current contract and measured limitations.

## Current product surfaces

- Single-track selections from Search, Artist and personalized Home start a
  related-track radio that replenishes the queue automatically. Artist Play All,
  album, Library and personal playlists use closed collection queues. No manual
  Autoplay switch; the queue context determines behavior.
- Personalized Home automatically loads taste shelves from local listening and
  saved music, artist discovery with anchored profile images, and listening
  history. Per-session cache and bounded requests; View More extends the chosen
  shelf via independently verified initial anchors without duplicate tracks.
  Only selected public seed metadata goes to recommendation services.
- Regional charts load using device locale or optional selected country,
  with clearly labeled global fallback where a regional feed is unavailable.
  No IP/GPS inference; chart rank is not recording identity.

The probe and implementation history below is retained for debugging. Later
owner-approved decisions supersede earlier experimental descriptions.

## Source feasibility (2026-12-23, public metadata probes only)

| Source | Actual observation / decision |
| --- | --- |
| [MusicBrainz search and URL/recording lookups](https://musicbrainz.org/doc/MusicBrainz_API) | Keyless with contact User-Agent and documented 1 request/sec. Turkish Sezen Aksu Gülümse returned two recordings at 302400/344408 ms. Some Iranian/international requests returned 503/504, timeout or TLS errors on this Mac. Abstain on multiple eligible recordings, request errors, or incomplete identity evidence. |
| [ListenBrainz Labs Similar Recordings](https://labs.api.listenbrainz.org/similar-recordings) | Anonymous GET produced 93 rows for known MB recording Nine Inch Nails Closer; examples Marilyn Manson The Beautiful People and A Perfect Circle The Outsider. A Queen example gave empty results; other attempts had TLS/EOF. Labs is experimental. No SLA or broad quality coverage claimed. Algorithm was listed by the live public form. |
| MusicBrainz recording URL relations | A Perfect Circle The Outsider returned an explicit Spotify track URL. No proof of direct playable URL for every candidate; only validated link relations used, metadata-only anchors use existing playback identity discovery if enabled. |
| SoundCloud / Last.fm / Spotify recommendations | Excluded as new sources since their documented endpoints require auth/key or restricted access. Existing playback behavior unchanged. |
| [Apple public RSS builder](https://rss.marketingtools.apple.com/) | Anonymous Turkish storefront feed returned HTTP 200 with 10 songs; Iran returned 500. Display actual source/region/time, original Apple link and explicit search action, no fabricated Iran chart. Data-source terms and release distribution review remain Goal 9. |
| [ListenBrainz sitewide weekly recording stats](https://listenbrainz.readthedocs.io/en/latest/users/api/statistics.html) | Documented keyless public statistics; live request timed out on this Mac. Optional GLOBAL community chart, never called a universal worldwide chart. Unavailable state on failure. |

The current sample establishes an actual keyless related response and Turkish
chart. It is **not** a statistically representative 10–15-seed benchmark, nor
proof of native playback or Persian coverage. Further sample testing across
Persian/Turkish/international recordings, rare artists and versions remains
necessary. Never disable TLS verification or disguise blocked requests.

## Implementation contract

- Pure Dart keyless client, public chart client, ranker and typed candidate/
  evidence. Exact/unique title + credit + duration or ISRC for a metadata seed;
  if no full duration, an exact public recording URL relation is required.
  No inferred equivalence promoted to native identity. Artist-name affinity
  is a suggestion, not a merge. Related rows link back to the queried seed;
  missing/mismatched/unknown schemas abstain.
- Direct streaming-page relations scoped to recognized providers and parsed
  through existing canonical track parser. Only one eligible provider link
  per recommendation, no guessed cross-provider union. Spotify metadata only,
  existing strict playback resolution handles it. Provider policy and
  generation rechecked before admission and playback. No disabled provider
  new recommendation calls; local-only private metadata never leaves device.
- Fixed hosts, HTTPS, no redirects/key/cookie, bounded JSON bodies, timeout,
  at most five recording lookups per query, one in-flight request, 1.1s
  MusicBrainz pacing, 401/403/429/503 backoff, bounded short memory cache.
  Source failures never interrupt an active player. Metadata-only next track
  preparation, no speculative yt-dlp or media extraction/downloads.
- Deterministic initial rank: strong public track association then local
  shared-artist evidence, soft two-per-artist diversity, exact-link exclusion
  for current, upcoming, previous and dismissed, deliberate duplicate manual
  occurrence untouched. For You recency/actual listened time, saved/follow
  artist affinity, weak local exact search text; remote one seed at explicit
  refresh. No learned embeddings or match-quality claims without evidence.
- Queue origin flag separate from existing manual flag/playlist occurrences.
  Search and artist single-track selections start a session-scoped related
  queue. Album, artist Play All, library and playlist collection selections
  start closed queues. Related refill occurs below 2 eligible upcoming items
  with at most 5 recommendations, preserving manual order. New context resets
  the recommended tail; manual add precedes it. Clear suppresses refill until
  a new related context or explicit Track Radio action; Repeat wins; pause,
  stop, new track, policy or epoch changes reject late results. Existing queue
  advancement/background handoff unchanged, no unbounded end-of-track wait.
- Track Radio action uses same engine and does not restart the current track.
  Queue status/labels and one Discover entry on empty Search/Home, preserving
  navigation and explicit search. For You and Charts run only on user action,
  no automatic location or search history upload. Chart item searches by its
  title/artist instead of silently claiming an exact TuneHub recording.
- ARB en/fa, no new dependencies, no account/keys. Regional selection and
  related queue mode remain session-only. Home page does not issue
  recommendation traffic on open.

## Verification and remaining work

Add deterministic provider fixture, ranking, local fallback, UI and queue
race tests. Full core/app regression and analyzer are separate. Manual
native acceptance: test radio from several entry points, ensure queue manual
priority and repeat remain correct, test lock-screen/end-of-track and offline,
For You with genuine history, TR chart and unavailable IR. Assess relevance
and playable candidate coverage; local fallback cannot discover new music if
public data unavailable. Further work: negative feedback/skip/completion
signals, longer-term multi-seed radio quality
and actual native next-track prefetch only after evidence, broad chart coverage,
policy/licensing and release verification. No claim of production readiness.

### Further real-source observations

The exact MusicBrainz recording IDs for Sezen Aksu Gülümse
(13d3aae6-8fb5-42b3-bfdb-7d2701113e5d) and Reza Pishro / Tech N9ne / Yas SEPAR
(Shield) (df9398c3-b0f3-4623-a83e-cbd800230208) both returned HTTP 200 with
empty similarity lists using the long-window and 180-day Labs algorithms.
Similar Artists for Reza Pishro also returned an empty result. A separate
MusicBrainz artist catalog lookup returned 503; no retries or bypasses.
Therefore the keyless online association adapter has demonstrated data but
not sufficient Persian/Turkish catalog coverage. Local fallback and honest
empty results are essential. Investigate additional genuinely keyless sources
with authorization before claiming broad recommendation quality.

Exact cumulative code verification: root Dart analysis clean and 175 tests
passed. Flutter analysis clean and 527 app tests passed, 2 platform skips.
All new API requests require no keys; tests use offline synthetic HTTP fixtures.
Native manual quality, network behavior and playback handoff remain pending.

macOS Debug candidate built successfully with the pinned runtime on
December 23 and the bundle passed codesign verification. Not launched or
installed on iPhone; manual acceptance remains pending. No commit or push.

## Independent continuation — 2026-12-23

All probes used public example tracks, HTTPS, anonymous documented GET requests
and a contact User-Agent. No personal data, account or playback extraction was
used. This is a small convenience sample, not a representative evaluation.

| Public seed | Apple song search (max 10) | MusicBrainz recording search | Official artist radio observation |
| --- | ---: | --- | --- |
| Googoosh — Man Amadeam | 2 (including a Fariborz Lachini piano cover; Googoosh spelling Man Amadeh-Am) | 503 | Artist search 503 |
| Ebi — Shab | 9 (includes Shab Geryeh versions) | 503 | Explicit Iranian Ebi artist MBID yielded Siavash Ghomayshi and Hayedeh, plus Ebi |
| Sezen Aksu — Gülümse | 10 (studio and live) | 2, 302400 and 344408 ms | Barış Manço, Tarkan, Ajda Pekkan, Sezen Aksu |
| Tarkan — Şımarık | 10 (including a trap adaptation) | 503 | Mustafa Sandal, Lady Gaga, Rihanna and Tarkan; mixed relevance |
| Queen — Bohemian Rhapsody | 10 (several live/edited versions) | 239, truncated | AC/DC, Led Zeppelin, Elton John and Queen |
| BTS — Dynamite | 8 (live, remix, studio) | 503 | Artist radio not queried |

The documented [ListenBrainz radio API](https://listenbrainz.readthedocs.io/en/latest/users/api/core.html)
returned five recording IDs each for Persian pop, Turkish pop and progressive
rock tag radio at popularity range 70–100. These are genre suggestions, not
recording associations. Of five sampled tag/artist-radio recording URL
lookups, two Persian tag lookups returned 503, Seni Hala by Derya Yıldırım &
Grup Şimşek had one eligible Spotify metadata page, and Barış Manço's Ölüm
Allah'ın Emri / Tarkan's Sevdanın Son Vuruşu had no streaming relations.
Ebi radio follow-up: Siavash Ghomayshi — Naameh and Hayedeh — Shabeh Eshgh
had no streaming relations. Arash & Ebi — Ey Yar Begoo had two Spotify
recording URLs, which cannot be automatically reduced to one exact anchor.
Ebi and Sezen artist detail (tags) requests returned 503. Artist search
returned Ebi's positive Persian pop tags and Tarkan's Turkish pop tags,
but Ebi is an ambiguous name. Exact artist identity must precede any use.
Reza Pishro artist search returned 503.

[MusicBrainz recording browse](https://musicbrainz.org/doc/MusicBrainz_API#Browse)
with artist MBID, URL relations and artist credits (limit 20) returned 503
for Ebi and Sezen Aksu. Queen returned 20 recordings, one with streaming
relations (’39, two Spotify links, plus unsupported providers). This is
same-artist catalog evidence only. Apple returned search results for 6/6
examples but provided no supported provider IDs, and search rank does not
establish similarity. [Apple's documented search terms](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/index.html)
restrict use of promotional content. No Apple recommendation adapter or
artwork/preview usage was introduced. Deezer was not adopted because documented
anonymous permission and working access were not established. ListenBrainz
metadata name lookup is excluded because its current docs require a token.

Implementation: after bounded recording-similarity lookups return no eligible
pages, use the exact seed recording's single artist MBID for official artist
radio. Prefer different artists, verify each returned recording credit/ID
and explicit provider page. If empty, try a positive seed-recording-specific
regional genre tag, then a single bounded same-artist MusicBrainz catalog
page. The tag allowlist is intentionally conservative. Evidence is stored
on the candidate, ranking recording association above artist radio above
same-artist above genre; local shared artist remains available. Cache keys
include current provider eligibility, empty results have short TTL, and
per-host backoff isolates independently documented endpoints. At most five
recording detail lookups, one catalog page and one radio query per type;
MusicBrainz pacing stays 1.1s. Individual request timeout 4s, best-effort
12s query deadline and existing app cancellation/15s cap. No seed is sent
without a public enabled track page; Spotify-only policy does not trigger
recommendation traffic. Artist radio does not establish a recording-equivalence
relation. Manual queue behavior and playback restrictions are unchanged.

Material limitations: actual cross-artist Persian relatedness was observed,
but zero unambiguous enabled-provider pages in the three Ebi radio samples.
Turkish and international artist radio had plausible matches and weak
cross-genre associations. The sampled direct-link yield is low and MB 503s
are frequent. The fallback cannot overcome missing or ambiguous seed IDs,
missing URL relations, disabled providers, or access/rate limits. Native
autoplay, lock screen and actual playback coverage remain unverified.

Independent recording-similarity recheck: the documented Labs algorithm
returned 0 rows (HTTP 200) for all three public recording IDs queried:
Sezen Aksu Gülümse (302400 ms), Reza Pishro / Tech N9ne / Yas SEPAR Shield,
and Queen Bohemian Rhapsody (333133 ms). Recording associations remain the
strongest evidence when available. A successful exact MusicBrainz search
already contains the artist credit MBID, so the fallback reuses that evidence
without requiring an additional seed detail request.

Deezer's official API documentation redirected to developer login during
verification. No anonymous endpoint probe or integration was attempted.

### Continuation verification

Final root Dart analysis clean, 178 tests passed. Full Flutter suite passed
528 tests with 2 existing platform skips and clean Flutter analysis before
the final seed-credit reuse optimization. Final Flutter analysis clean and
14 focused tests passed afterwards (related loader, autoplay, For You and
recommendations page). Coverage includes recording/artist/tag/catalog evidence,
exact links, provider eligibility, privacy, ranking, queue priority and
cancellation. All tests run offline, including simulated playback. No native
app launch, device installation, build, commit or push in this continuation.

Files changed in this continuation:
- `lib/src/application/keyless_recommendations.dart`
- `lib/src/application/recommendation_ranker.dart`
- `app/lib/features/recommendations/application/related_tracks.dart`
- `test/keyless_recommendations_test.dart`
- `app/test/related_tracks_test.dart`
- `docs/goals/08/README.md`

Next bounded task: measure admitted and actually playable recommendations on
owner-approved public native seeds, including Persian and Turkish examples,
with exact provider-page evidence. Improve coverage only with corroborated
keyless metadata sources; resolve remaining MusicBrainz availability and
sparse links without weakening identity or playback checks.

## Targeted batch metadata pass — 2026-12-23

The implementation uses anonymous ListenBrainz batch recording metadata for
the exact seed and for bounded direct, artist-radio and tag-radio candidate
pools. Requests use the documented artist and tag inclusion flags
(`inc=artist+tag` on the wire). The pool is capped at 12 direct recordings,
12 artist-radio recordings and 16 tag-radio recordings per query. Admission
requires the requested map key, a nonempty recording title, a consistent
combined artist credit with valid artist MBIDs and an explicit canonical
streaming relation unique within its enabled provider. A missing or invalid
batch row can fall back to exact MusicBrainz recording detail within the
existing bounded budget. A valid batch row without eligible pages abstains.
The candidate records whether recording metadata came from the ListenBrainz
batch or MusicBrainz. Spotify links remain metadata anchors.

If MusicBrainz seed lookup fails or is ambiguous, public Labs recording search
can supply a recommendation-only seed after a unique exact title and credit
match and a second exact-MBID batch check with independently known duration
within 2 seconds or a matching canonical streaming page. Explicit 401, 403 and
429 responses suppress this fallback. Private local-only seeds and Spotify-only
provider policy generate no recommendation requests. The fallback never
writes the seed MBID into persistent identity. Positive specific attested tags
from the validated recording, credited artists or release group are eligible
for genre radio. Generic geographic tags remain insufficient. Sparse stronger
results can be supplemented with weaker evidence, retaining the existing
ranking and manual queue priority.

### Live public sample

The actual Dart recommendation client was exercised with three public seed
tracks whose title, full credit, duration and explicit pages were obtained
from the independently documented public batch endpoint. Each query started
without a preassigned recommendation MBID. No personal history, playback
extraction, account, key or cookie was used.

| Seed | Seed resolution | Admitted recording candidates | Evidence and page coverage |
| --- | --- | ---: | --- |
| Reza Rozim feat. Saeed Majazi — Joft (243000 ms) | MusicBrainz HTTP 200 | 5 | Genre radio with batch metadata. Deaf Language, Sourtme, Iran+, VasVaseye Lams, Nightmare \| VIDEO Version. All five had direct Y/YM or SC pages. |
| Reza Rozim feat. Nefrat-0 51 & Hesam Jebreili — KhazoOn (286000 ms) | MusicBrainz 503, Labs exact search and corroborating batch HTTP 200 | 5 | Genre radio with batch metadata. Joft, The Berlin Wall, Lier, Lady January, Afsoos. All five had direct Y/YM or SC pages. |
| Derya Yıldırım & Grup Şimşek — Seni Hala (186653 ms) | MusicBrainz HTTP 200 | 5 | Genre radio with batch metadata. Bulunur Mu, Ordunun Dereleri, Ey Şahin Bakışlım, Üç Kız Bir Ana, Automation. All five Spotify metadata only. |

The three queries made five, six and five HTTP requests respectively, excluding
the single initial public seed fixture batch request. These are source-client
admissions before app-level exclusion and diversity ranking. They demonstrate
material link coverage on these particular public examples, with ten direct
provider-page candidates and five Spotify metadata anchors. Persian results
were concentrated on one artist and Turkish genre results included a mixed
cross-genre association. No evidence establishes audio availability or broad
catalogue coverage. None of the returned candidates was played.

### Verification

- Focused core: 9 tests passed, including realistic batch schema, sparse
  links, mismatched credits/invalid IDs, weaker fallback, provider restrictions,
  refusal/backoff, ranking and caching.
- Full root Dart: analysis clean, 180 passed.
- Focused Flutter: 14 passed (related tracks, autoplay, For You, recommendation
  page). Full Flutter: analysis clean, 528 passed, 2 existing platform skips.
- No changes to playback or manual queue implementation in this pass.
- Changed files: `lib/src/application/keyless_recommendations.dart`,
  `app/lib/features/recommendations/application/related_tracks.dart`,
  `test/keyless_recommendations_test.dart`, and this report.
- Next task: owner native acceptance and listening-quality evaluation,
  including exact playable-source availability, other Persian/Turkish seeds,
  and Spotify metadata-only anchors. This remains a development candidate.
- Final macOS arm64 Debug build succeeded with `flutter build macos --debug
  --no-pub`. The incremental build initially had stale outer-bundle seals
  for two individually valid frameworks. Refreshed the existing ad-hoc
  outer signature, preserved and byte-compared entitlements, and verified
  the complete bundle with `codesign --verify --deep --strict`. Output:
  `app/build/macos/Build/Products/Debug/TuneHub.app`. Flutter emitted its
  existing Swift Package Manager compatibility warning for the media kit
  plugins. No app launch or installation, no commit or push. Native playback
  and all other target devices remain untested in this pass.

## Owner manual follow-up — primary artist coverage and queue status

The owner reported that enabling Autoplay from an attached local playback of
SEPAR (Shield), credited to Reza Pishro, Tech N9ne and Yas, produced only three
Pishro tracks. The relevant failure modes were a missing recording association,
missing batch seed metadata, a single-artist-only radio gate, and a tag allowlist
without Persian/Iranian rap. Existing local shared-credit ranking could also
favor guest credits. No private file or listening-history inspection was needed
to investigate this observation.

Implementation scope:

- Reuse an exact recording's first credited artist ID when the first credit
  agrees with the seed. If recording resolution/detail is unavailable, use
  documented [Wikidata Action API](https://www.wikidata.org/wiki/Wikidata:Data_access)
  exact entity search and labels/aliases, requiring one exact entity and one
  unique nondeprecated P434 value, then corroborate the exact artist name and
  ID using the [ListenBrainz artist metadata API](https://listenbrainz.readthedocs.io/en/latest/users/api/metadata.html).
  This is artist affinity only and does not establish or persist seed recording
  identity. No name-based recording merge.
- Collaborative seeds use primary-artist radio and positive specific tags
  attested to that artist. Persian/Iranian rap and Iranian hip hop are allowed;
  rap/hip-hop tags precede pop when both exist. Genre radio supplements sparse
  or artist-concentrated results. Existing explicit recording-link validation,
  provider restrictions, bounded batch and detail budgets, 12-second deadline,
  backoff and five-item output remain. Local affinity uses the primary credit.
- Attached public seed pages must pass the existing attachment-anchor and
  canonical pasted-link validation. Local-only seeds are never requested.
  The local playback duration is excluded from remote lookup for attached
  seeds; any duration used comes from the selected item's metadata.
- Queue distinguishes local library/history evidence, online recording,
  artist and genre evidence using generated English/Persian messages. Loading,
  empty and limited results are visible. A new refill is permitted when eligible
  pending count falls below two following a sufficient queue, retaining the
  current occurrence/policy/epoch guard against repeated empty attempts.
  Manual occurrences, repeat and clear suppression remain in the existing path.

Public live evidence from this continuation: the artist metadata endpoint
returned HTTP 200 for Reza Pishro, with matching artist MBID
27de4f0c-3b95-41e1-a49e-4d1cb864c3d3 and the explicit Wikidata relation Q6411090.
It listed positive tags for hip hop, Persian pop and Persian rap.
The public Spotify artist page was
https://open.spotify.com/artist/0u4qrFczDmAsJesHPgbnru (artist metadata only).
Persian rap tag radio returned HTTP 200 and 16 positive recording IDs. The
subsequent batch metadata request timed out, and a smaller independent
five-recording sample also timed out. Thus this live check verifies artist
and genre evidence but establishes zero new admitted recording pages or
playable tracks. No audio extraction, access-control bypass, credentials or
protected endpoints were used.

Regression evidence: 181 root Dart tests passed, including 10 focused
recommendation tests (multilingual collaboration, unavailable exact lookup,
known recording with missing batch/detail, canonical links and refusal).
Root analysis clean. Flutter full suite 530 passed, 2 existing platform skips.
Flutter analysis clean. The initial full app run exposed missing ARB message
descriptions; the localization contract was repaired and full suite rerun.
Widget regression verifies loading, limited and empty queue messages.
Autoplay regression uses synthetic, uncached candidate pages and checks refill
after removals, manual priority, empty-attempt guard and stale cancellation.

Changed files in this follow-up: core recommendation client/ranker and
`test/keyless_recommendations_test.dart`; app related-track loader,
music queue/controller, queue sheet, en/fa ARBs, `app/test/autoplay_test.dart`
and `app/test/playback_test.dart`; this report. No commit, push, install,
or native launch. Remaining: real-device playback coverage and listening
quality of the primary-artist/genre path under normal network conditions.

macOS arm64 Debug build succeeded at
`app/build/macos/Build/Products/Debug/TuneHub.app` using
`flutter build macos --debug --no-pub`; `codesign --verify --deep --strict`
passed. The existing Swift Package Manager plugin compatibility warning was
reported by Flutter. The app was neither launched nor installed. Current
native session was left untouched. No mobile or other desktop native playback
was verified in this follow-up.

Independent final source-client check: using the public official YouTube
recording page for SEPAR (Shield) (r6qM8uSNjjU), mixed-script artist credit
[Reza Pishro, Tech N9ne, یاس], and public 433000 ms duration, the final
Dart adapter admitted **5** candidates in 3004 ms. MusicBrainz returned
503; public Labs search, Wikidata search/entity, ListenBrainz artist
metadata, artist radio, and two recording batch/tag operations succeeded.
All five genre-radio admissions are by Reza Rozim or his collaborations
(VasVaseye Lams, Bia2KING, Lier, Trash, She're Barfi), each with explicit
YouTube and/or SoundCloud track pages. This is cross-primary-artist
coverage, but the public tag catalogue is concentrated on a single
different artist; it does not prove either broad diversity or actual
playback. No listening history was sent and no audio was played.

### Targeted native Autoplay diagnostic build

Scope: opt-in stdout only under `TUNEHUB_RECOMMENDATION_TRACE=true`.
Fixed stages, booleans, counts, endpoint labels, HTTP statuses, exception
runtime types and elapsed times cover queue gates, request versus queue
anchors, public seed eligibility, remote lookup/backoff/cache, candidate
admission, exclusion and cancellation. No recording identifiers, raw URLs,
queries, titles, credits, paths or history contents are emitted by these traces.
Synthetic Library projection test verifies an attached exact YM reference
with missing public duration reaches the remote source with a null duration
and without the local attachment reference. No verified integration defect
was reproduced offline; recommendation and identity behavior is preserved.

Files changed in this pass:
- `app/lib/core/diagnostics/debug_diagnostics.dart`
- `app/lib/features/playback/application/playback_controller.dart`
- `app/lib/features/recommendations/application/related_tracks.dart`
- `lib/src/application/keyless_recommendations.dart`
- `app/test/related_tracks_test.dart`
- This evidence section.

Focused Dart analysis clean and 10 tests passed. Focused Flutter analysis
clean and 16 tests passed (related tracks, Autoplay, For You and recommendations
page). No failures or skips in either focused suite. Diff whitespace check
clean. macOS arm64 Debug build succeeded with
`flutter build macos --debug --no-pub --dart-define=TUNEHUB_RECOMMENDATION_TRACE=true`;
bundle codesign verification passed. Native app not launched or closed,
no personal files inspected, no commit/push. Other platforms untested.
Next task: owner reproduces native Autoplay and collects lines containing
`[TuneHubRecommendation]` to identify the observed failing gate.

### Verified-network-failure follow-up

Owner native trace reported intermittent TLS hostname mismatch for
api.listenbrainz.org and MusicBrainz, with a separate request admitting five
remote candidates. The fix preserves HTTPS validation and keyless requests.
The core reports unavailable attempts separately from valid empty results,
does not cache failed empty attempts, retains usable partial results, and
applies a 30-second host backoff after failed transport sends in addition to
existing HTTP backoff. The legacy list APIs remain callable. The loader
retains local fallback and carries remote availability into Autoplay.
When fewer than two recommended entries remain after remote failure, the
queue shows temporary unavailability and a localized manual retry action.
Retry advances the existing attempt epoch and still observes host backoff.
Repeated playback ticks no longer emit Autoplay gate traces; request and
outcome traces remain explicitly opt-in.

Files changed in this follow-up:
- `lib/src/application/keyless_recommendations.dart`
- `app/lib/features/recommendations/application/related_tracks.dart`
- `app/lib/features/playback/application/music_queue.dart`
- `app/lib/features/playback/application/playback_controller.dart`
- `app/lib/features/playback/presentation/queue_sheet.dart`
- `app/lib/l10n/app_en.arb` and `app/lib/l10n/app_fa.arb`
- `test/keyless_recommendations_test.dart`
- `app/test/autoplay_test.dart` and `app/test/playback_test.dart`
- This report.

Verification: root Dart analysis clean, full suite 182 passed, focused
recommendation suite 11 passed. Flutter analysis clean, full suite 532
passed and 2 existing platform skips, final focused playback/Autoplay/related
suite 64 passed. Offline fixtures verify TLS failure, per-host backoff,
valid-empty caching, local fallback, manual retry and queue status.
Diff whitespace check clean. Normal macOS Debug build succeeded using
`flutter build macos --debug --no-pub` with no recommendation tracing
define; `codesign --verify --deep --strict` passed for
`app/build/macos/Build/Products/Debug/TuneHub.app`. Existing Swift Package
Manager compatibility warning for media kit plugins remains. No launch,
installation, commit or push. Native TLS recovery, playback and other
platforms remain unverified. Next task: owner checks the normal macOS
build's unavailable/retry behavior during actual network conditions.

## Radio quality admission and benchmark evidence

Owner feedback: Reza Rozim was a poor recommendation for Reza Pishro. The
earlier genre-radio admissions in this file were valid genre matches but
did not establish the musical relationship required for automatic playback.

Current behavior:

- Genre radio and unrestricted similar-artist radio no longer admit automatic
  candidates. The app loader and recommended queue also reject these legacy
  evidence types. Explicit manual additions remain available.
- Establish the seed recording through existing exact title/full credit and
  duration/ISRC or explicit canonical recording URL evidence. Ordered verified
  artist credits identify the primary seed artist. An unresolved seed, a
  name-only search or a combined coequal credit cannot start artist radio.
- Use one documented MusicBrainz recording browse of at most 40 rows for the
  primary artist. Count verified structured co-credits across distinct
  normalized song titles, with the seed artist ID explicitly present. Require
  at least two distinct titles for a recurring collaborator. Then browse at
  most two of those artists (40 recordings each). Only recordings led by the
  respective verified artist qualify for their catalog. Single collaborations,
  duplicate titles, guest-only candidate credits, and unrelated radio groups
  cannot fill the queue. The official ListenBrainz artist radio endpoint can
  supply additional tracks only for the verified primary or recurring
  collaborators. A track's listen count does not establish artist relatedness.
- The existing recording association algorithm accepts matching seed MBID,
  matching recording title and structured credits, score at least 15 (the
  algorithm's published threshold), and an explicit eligible recording page.
  Preserve recording MBID and normalized title plus primary credit as
  recommendation-only ranking and duplicate exclusion metadata. Limit radio
  results to two per primary artist, including differently credited guest
  combinations. Persistent recording identity is unchanged.
- Local evidence remains on device. The related loader recognizes repeated
  actual consecutive listens to two exact public references on at least two
  separate days within 60 days, with at least 30 seconds listened per event
  and at most 30 minutes between the end of the first and start of the next.
  Same-primary local affinity is still available. Existing history does not
  record trustworthy skip/completion labels. For You retains its existing
  recency weighting. The remote request sends one sanitized public seed only.
- Preserve the request deadline, maximum five recording detail calls, one
  in-flight request, MusicBrainz pacing, provider gating and exact canonical
  streaming relations. No API key, new account, credentials, redirects,
  hidden media URL, access workaround or disabled-provider operation. Empty
  or partial failed attempts are not cached as successful results. Gateway
  502/504 back off alongside 503. Explicit queue retry and manual priority
  remain intact.

### Live public benchmark (2026-12-23)

Source contracts: [MusicBrainz recording browse](https://musicbrainz.org/doc/MusicBrainz_API#Browse),
[ListenBrainz radio](https://listenbrainz.readthedocs.io/en/latest/users/api/core.html#radio),
[MLHD dataset hoster](https://labs.api.listenbrainz.org/mlhd-similar-recordings),
[association algorithm parameters](https://listenbrainz.readthedocs.io/en/latest/developers/commands.html).
Verified MLHD form returned HTTP 200 and listed
`session_based_mlhd_session_300_contribution_5_threshold_15_limit_50_skip_30`.
Only public examples were probed. No private history, skip events, search
logs or personal files were inspected or sent.

| Public seed or pair | Actual result | Admission/coverage conclusion |
| --- | --- | --- |
| Reza Pishro artist `27de4f0c-3b95-41e1-a49e-4d1cb864c3d3` | Initial official recording browse HTTP 502; a later ordinary recheck after cooldown returned HTTP 200, 11 recordings and nine distinct co-credited artist IDs | Two recurring pairs qualify; seven one-off collaborators do not. Only SEPAR had explicit supported streaming relations in the seed catalog. |
| Ho3ein `4780344b-2970-4096-b1d8-ababda37415d` and Amir Tataloo `69617e20-4ed0-4652-9841-e56e0b6e3741` | Ho3ein browse HTTP 200 (4 rows, 2 lead credits, zero supported links); Tataloo browse HTTP 503. A later independent official Ho3ein artist-radio probe failed TLS hostname verification. | No live cross-artist track admissions established. No further requests to the refused/unavailable hosts. |
| Pishro — SEPAR (Shield), `df9398c3-b0f3-4623-a83e-cbd800230208` | MLHD HTTP 200, zero rows | No association from this dataset. |
| Pishro & Ali Owj — Nojavooni (`8a2200f3-ffa9-4d8e-a008-f684023b8c7b`), Pishro & Hichkas — Bazam Kalan (`cb179035-2576-46cf-ac54-86c5430d7f2d`), Pishro — Barandaz (`c301ee16-a33f-4fb6-9926-ac4638a80749`) | Public Labs search returned these recordings; three normal MLHD GETs failed certificate verification (hostname mismatch) | Unknown association coverage, no admission. |
| Sezen Aksu — Gülümse, `13d3aae6-8fb5-42b3-bfdb-7d2701113e5d` | HTTP 200, one seed-matched MLHD pair, Yeni Türkü — Aşk Yeniden (`5cc8794a-5c8d-46cd-be42-b915116ea4d8`), score 18. Candidate metadata TLS EOF. | Plausible pair but no exact candidate streaming relation verified. |
| Portishead — Roads, `8a49dba0-253a-4535-b87f-78bb035336ce` (batch seed title and credit independently verified HTTP 200) | HTTP 200, 100 rows returned; first three matched the seed and were Massive Attack — Teardrop (26354), Angel (19011), Inertia Creeps (12230), batch metadata HTTP 200 | Three candidate MBIDs with explicit supported page relations, two independently checked public official videos below. |

The public [Pishro MusicBrainz discography](https://musicbrainz.org/artist/27de4f0c-3b95-41e1-a49e-4d1cb864c3d3)
corroborates the single collaboration with Hichkas and the SEPAR credit.
The successful official browse independently verified these recurring pairs
by structured artist MBID and two distinct recording MBIDs:

| Collaborator | Recording pair | Outcome |
| --- | --- | --- |
| Ho3ein | [Gorg](https://musicbrainz.org/recording/4c81ac96-8830-43be-8698-bf1494447f77) and [Jangale Tarik](https://musicbrainz.org/recording/b1cb941f-086f-4da3-9d3e-9df83ea2ffaf) | Graph eligible; no supported lead-track pages in the sampled catalog. |
| Amir Tataloo | Same two independently structured credits | Graph eligible; collaborator browse unavailable (503). |
| Mehrad Hidden, 30Bam, Ali Owj, Hichkas, Tech N9ne, Yas, PutaK | One title each | Insufficient recurring evidence for graph admission. |

On the seed browse, the exact SEPAR recording had
[YouTube](https://www.youtube.com/watch?v=r6qM8uSNjjU) and
[Spotify](https://open.spotify.com/track/76pfGRr1TiOUeaFW8vpVZd) streaming
relations. This is useful same-primary catalog evidence for a different
eligible Pishro seed, subject to seed/current exclusions and enabled providers.
It cannot be recommended back to its own radio. Spotify remains metadata
only, and no playback has been verified. No named artist is special-cased
in implementation.

International sample links from public recording metadata:

- Teardrop `f3bba4cd-8018-468b-902e-bc8f029593e5`:
  [YouTube official artist video](https://www.youtube.com/watch?v=u7K72X4eo_s).
- Angel `8e74dd9d-e5a3-4acd-918a-c36a0f8cda84`:
  [YouTube official artist video](https://www.youtube.com/watch?v=hbe3CQamF8k).
- Inertia Creeps `cb704029-adf6-408f-b91b-6883df02540a`:
  [YouTube recording relation](https://www.youtube.com/watch?v=w3mn7EC-skg)
  (relation only, page content not independently checked).

MLHD is documented and some associations are meaningful, but sparse or
unavailable on the requested Persian seeds and the Turkish candidate lacked
verified pages. It remains experimental and is not integrated. No direct
audio extraction or native playback took place. Similar Artists previously
returned an empty result for Pishro, and the artist-credit lookup returned
credit IDs without sufficient recording/name corroboration. The refused
top-recordings endpoint and Deezer are excluded.

### Scope and verification

Changed in this quality pass: `lib/src/application/keyless_recommendations.dart`,
`lib/src/application/recommendation_ranker.dart`,
`app/lib/features/recommendations/application/related_tracks.dart`,
`app/lib/features/playback/application/music_queue.dart`,
`test/keyless_recommendations_test.dart`, `app/test/related_tracks_test.dart`,
`app/test/autoplay_test.dart` and this report. Pre-existing worktree changes
were preserved. Offline fixtures cover repeated co-credit pairs (seed artist
also appearing as a guest), unrelated and guest-led track exclusion, ambiguous
combined credit, weak genre/radio rejection, exact link restrictions,
structured diversity, local qualified sequence, no-cache startup, cancellation,
backoff, keyless requests/privacy and manual queue behavior.

Root Dart analysis clean; full suite 185 passed, 0 failed. Flutter analysis
clean; full suite 534 passed, 2 existing platform skips, 0 failed before the
last core-only structured-credit refinement. Final root checks above include
that refinement. Final Flutter analysis clean and all 19 focused tests
passed. Normal macOS Debug build succeeded. An additional deep signature
check initially identified an outer seal mismatch for the individually
valid objective_c.framework after incremental compilation. Moving that
generated app bundle aside and rebuilding using the normal
`flutter build macos --debug --no-pub` command produced
`app/build/macos/Build/Products/Debug/TuneHub.app`; the final
`codesign --verify --deep --strict` passed. No signing configuration,
runtime trust or build source changes were made. The app was never launched
or installed. Native playback and mobile/Linux/Windows behavior remain untested
in this pass.

Next bounded task: use owner-approved native public Pishro seeds and record
the actual admitted/played pages when MusicBrainz is available. Quantify
recurring collaborator and link coverage across a representative Persian,
Turkish and international sample. Do not relax admission to compensate for
missing results or claim native playback/release readiness.

## Independent MLHD and Apple catalogue continuation — 2026-12-23

Owner-approved scope: independent, public, keyless candidate evidence with the
existing strict queue admission rules. The MLHD dataset uses the official Labs
`mlhd-similar-recordings/json` endpoint with
`session_based_mlhd_session_300_contribution_5_threshold_15_limit_50_skip_30`.
It is queried once when the standard co-listening pool yields fewer than five
artist-diverse admissions. Exact reference MBID, finite positive score, title,
credit, and MBID deduplication across datasets precede the same bounded batch
and recording-detail verification. `mlhdAssociation` records distinct evidence
and retains listening-association ranking. The existing standard algorithm
keeps its score floor. Both Labs paths share host refusal and TLS backoff.

Apple is a metadata catalogue only. An exact MusicBrainz artist ID and name
must be corroborated by artist detail containing a non-ended official Apple
Music or iTunes artist relation with one unambiguous numeric ID. Anonymous
[ID lookup](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/LookupExamples.html)
uses `entity=song`, `limit=20`, `country=us`, validates the returned artist
entity and track identity, and is paced at three seconds between requests.
At most two catalogue tracks are bridged per query through unique exact
MusicBrainz recording title, full artist credit and duration (within 2 seconds),
with the verified primary artist MBID among the structured credits and an
independent recording-detail check. A direct catalogue admission also requires
that artist to lead and a unique enabled-provider streaming relation.
`appleCatalog` preserves provenance; verified co-credits can contribute to the
existing two-distinct-title collaborator gate. Preview/artwork fields and Apple
pages are unused. Apple does not supply playback or provider identity.

For an ambiguous exact recording search, do not select a Labs recording by
name or duration alone. Up to five exact competing recording matches must
agree on the primary structured artist MBID. An independent batch or exact
detail response must corroborate the full seed credit and an enabled public
seed page before that artist's catalogue/radio is considered. This is local
recommendation evidence only; the original seed is never assigned a recording
or artist identity. Ambiguous artist IDs, missing corroboration, coequal
combined credits, disabled providers and unsupported pages abstain. No genre
or unrestricted radio filler was restored.

Earlier live public probes: MLHD Roads returned 100 associations
including Massive Attack; Gülümse returned one and SEPAR zero (see the earlier
benchmark for exact IDs and page evidence). The official [Pishro MusicBrainz
artist page](https://musicbrainz.org/artist/27de4f0c-3b95-41e1-a49e-4d1cb864c3d3)
shows Apple Music and iTunes external relations. Independent public probes
verified artist ID `622879833` and an anonymous US catalogue lookup with 21
rows including co-credits with Hichkas, Ho3ein and Tataloo. These are source
observations, not measured admissions by this new implementation. The Labs
form could not be reopened through the web research tool in this continuation.
Apple credits or editions that cannot be bridged exactly, whose catalogue
artist ID differs, or whose MusicBrainz recording lacks a supported streaming
relation cannot be admitted directly. Sparse catalogue links, rate limits,
storefront availability and MusicBrainz outages still limit coverage. No live
playback, device acceptance or release claim follows from these probes.

Files changed in this continuation: `lib/src/application/keyless_recommendations.dart`,
`app/lib/features/recommendations/application/related_tracks.dart`,
`test/keyless_recommendations_test.dart`, and this report. Existing worktree
changes were preserved. The five-detail shared budget, 12-second query
deadline, provider gating, canonical page checks, strict diversity and queue
priority continue to apply. Offline tests include valid MLHD, wrong reference,
zero score, deduplication, TLS failure/backoff, Apple ID lookup with exact
recording evidence and wrong credits, and ambiguous recording editions with
and without a corroborating public page.

Verification: root Dart analysis clean and full suite **189 passed, 0 failed**.
Flutter analysis clean and full suite **534 passed, 2 existing platform skips,
0 failed** before the final ambiguous-seed refinement. After that refinement,
all **19 focused Flutter recommendation/autoplay/For You/page tests passed**;
the final full root suite and analysis include it. No Python/runtime code
changed. No app launch, build, installation, commit or push was performed.
Native acceptance and coverage measurement remain pending. Next bounded task:
measure exact admitted/played pages from owner-approved Persian, Turkish and
international seeds, including the independent dataset/catalogue paths.

### Focused recording-miss correction

The actual live SEPAR (Shield) breadth benchmark used the ordered credits
[Reza Pishro, Tech N9ne, یاس], duration 433000 ms, verified public YouTube
track r6qM8uSNjjU and Spotify metadata track 76pfGRr1TiOUeaFW8vpVZd. It
returned unavailable with zero admissions: MusicBrainz recording search
returned HTTP 200 with zero exact matches, and Labs search failed TLS.
The ambiguous-edition branch could not help this case.

Restore a separate artist-affinity path for an unresolved recording when
no conflicting exact editions are known. The public seed must have a
canonical enabled track page. Wikidata exact label search must identify
one entity, with a corroborating label and one nondeprecated P434 MBID.
MusicBrainz artist detail must confirm that ID and exact name, or
ListenBrainz artist metadata must independently confirm them when detail
is unavailable. Previous live public evidence established Reza Pishro
Q6411090 and MBID 27de4f0c-3b95-41e1-a49e-4d1cb864c3d3.
Conflicting identities, combined coequal credits, private/offline-only
seeds and explicit host refusals abstain. The artist result is used only
for the existing catalogue and qualified recurring structured co-credit
paths, including the independently mapped Apple catalogue. No genre or
weak tag radio is introduced. No seed recording identity is assigned.
All operations use the existing HTTPS client, backoff, cancellation,
12-second deadline, and five recording-detail budget.

Changed files in this correction:
`lib/src/application/keyless_recommendations.dart`,
`test/keyless_recommendations_test.dart`, and this report.

Verification: root Dart analysis clean and full suite **190 passed, 0
failed**. Flutter analysis clean and focused related tracks, Autoplay, For
You and recommendations page suite **19 passed, 0 failed**. The offline
SEPAR regression verifies both artist corroboration routes and refusal
cases; the live benchmark was documented from the reported run and was
not repeated after this patch. No native build, device playback, app
launch, commit or push. Next task is repeating the public SEPAR benchmark
and measuring admitted and playable catalogue tracks under normal network
conditions.

Final independent live SEPAR retest after artist fallback: structured recording
matching still returned zero exact rows in MusicBrainz and Labs; Wikidata
search/entity and MusicBrainz artist detail succeeded (HTTP 200), establishing
the independent primary artist. The official artist catalogue then returned
HTTP 503 and the adapter respected MusicBrainz backoff. iTunes lookup returned
HTTP 200; exact recording bridges were unavailable during that backoff.
ListenBrainz artist radio and batch metadata returned HTTP 200 with three
recordings, but no eligible non-seed recording page. The final response was
unavailable, zero admissions, in 4.48 seconds. This verifies the artist
fallback and source expansion in actual calls, not improved Persian autoplay
admissions. No TLS or service backoff was bypassed.

## Exact candidate search handoff — 2026-12-23

Owner-approved continuation. Independently qualified association, primary
catalogue and recurring collaborator records can carry exact structured
credits and positive duration without a streaming relation. Existing explicit
pages remain preferred; weak genre/artist-radio evidence, conflicting or
disabled streaming relations, and competing metadata recordings do not
qualify for the missing-page handoff. A verified Apple artist-ID catalogue
can supply an exact single-primary-credit track during MusicBrainz backoff
from temporary failure, provided the catalogue title/credit is unique and
duration is known. Explicit authorization/rate refusals are respected.
Apple-only candidates have no invented MusicBrainz recording ID.

The Related Tracks loader attempts at most one metadata-only search of a
qualified missing-page candidate, with a two-second per-search wait inside
its existing fourteen-second remote deadline. It uses the current
policy-wrapped anonymous YouTube Music identity search (limit eight per
existing song/video section). This is deliberately limited to YM because
the existing general YouTube search has tentative video credits and
SoundCloud may bootstrap a client ID. One operation may remain in flight
until the adapter completes; subsequent handoffs are gated by that operation,
one-second minimum spacing and a two-minute failure backoff. Provider
generation and caller cancellation reject stale results. Search receives
only the candidate's public title and ordered artist names. Raw and display
titles, credits, duration within 2000 ms, canonical native page and eligible
provider must agree; multiple matching pages, tentative or partial search
results abstain. The selected page is marked with exact-search provenance,
without registering a cross-provider or MusicBrainz identity. No extraction,
new credential acquisition, search UI state mutation or queue reorder is
introduced. Existing queue generation and manual priority remain in force.

Files changed for this continuation: core
`lib/src/application/keyless_recommendations.dart`, app
`app/lib/features/recommendations/application/candidate_search.dart` and
`related_tracks.dart`, core `test/keyless_recommendations_test.dart`, app
`app/test/related_tracks_test.dart`, and this report. Existing unrelated
worktree changes are preserved. Offline fixtures cover a missing relation
with strong association and catalogue evidence, Apple temporary outage,
exact loader handoff, title/credit/order/duration mismatch, unknown duration,
multiple matching pages, cancellation, offline policy and genre exclusion.
The loader fixture injects the search response; actual third-party network
behavior, catalogue availability, native playback, and device acceptance
remain unverified. Identical published metadata cannot establish audio
fingerprint equivalence. No app launch, build, installation, commit or push.
Next bounded task: owner-approved live metadata and native playback coverage
measurement across the requested seed populations.

Final verification on the changed worktree: `dart analyze` clean,
`dart test --reporter expanded` **190 passed, 0 failed**;
from `app/`, `flutter analyze --no-pub` clean and
`flutter test --no-pub --reporter expanded` **535 passed, 2 existing
platform skips, 0 failed**. `git diff --check` passed for tracked changes.
No Python or native/runtime files changed in this continuation, and no device
or build checks were performed.

### Live public SEPAR search-bridge verification

After the initial implementation, a temporary Flutter metadata probe with
the same public SEPAR (Shield) seed returned one eligible related candidate
Reza Pishro — Darvish (sharedArtist evidence, 257578 ms, no source page).
The anonymous existing YM search returned 16 hits, zero warnings and two
exact candidates with duration 258000 ms and the same artist ID
UCqQhiAox0_6YMFl621JWazg; one official art-track audio (ATV) and one official
music video (OMV). Initial strict unique-page gate abstained.

The selector now prefers the single official ATV audio page when the *only*
other exact matching page is an official OMV with the same complete
provider artist IDs and identical reported duration. Two audio editions,
unknown types, conflicting artist IDs, differing durations and larger
ambiguous sets still abstain; no page/recording identities are merged.
Offline targeted tests and Flutter analysis passed.

A repeat of the public SEPAR metadata probe on the final selector
returned one Apple catalogue candidate, Reza Pishro — Ghabrestoone Hiphop
(duration 239464 ms; no direct page). Within 3.05 s the core provided the
candidate; the existing YouTube Music search returned 16 results,
zero warnings, and the exact selector admitted
https://music.youtube.com/watch?v=iI6nN_c6iGc. This independently establishes
a usable canonical provider page for a previously missing-link candidate,
not successful stream playback or cross-artist diversity. No audio
was extracted, no personal history queried, no keys added, and no app
was launched. The temporary live harness was removed.

### Native YouTube Music radio continuation (2026-12-23)

Owner-supplied live anonymous SDK 2.4.1 evidence: watch radio for the exact
SEPAR (Shield) video `r6qM8uSNjjU` returned 50 tracks despite limit 15.
Its first row identified Reza Pishro as primary, without a browse ID.
A later Pishro row (Rappere Ghadimi, `E1a212qa_PE`) supplied the structured
artist ID `UCqQhiAox0_6YMFl621JWazg`. The exact artist page returned name
Reza Pishro and a related shelf including Shayea, Ho3ein, Poori, Yas and
Hiphopologist. Radio included YAS — LaL (`LS60N2BBKag`), Shayea —
Belataklif (`1mO2JXzZ_rI`) and EpiCure & Ho3ein — 33 (`IdShbwYrn7w`),
alongside substantial US rap drift from guest Tech N9ne. The artist
catalog included Pishro & Hichkas — Bazam Kalan; the separate song-related
tab was guest-biased. These are empirical metadata observations supplied
by the owner, not fixtures for hardcoded artist relationships.

The anonymous YM adapter now samples at most 25 watch rows, corroborates
the first row's exact video/title/primary credit, derives an unambiguous
structured primary channel ID, and checks its exact artist page name.
Only radio tracks whose primary artist ID and name agree with the anchor
or its related shelf, and whose official audio/video metadata, duration
and structured credits are usable, are admitted. Cross-primary groups are
interleaved before repeats. No native ID is stored as a MusicBrainz ID.
Three-second per-call deadlines, six transport requests maximum, single
in-flight operation, pacing and failure backoff apply. Discovery generation
and cancellation guard transport and publication. The existing public
metadata source/search bridge remains the fallback when native rows are
absent. No new dependence on MusicBrainz for usable native candidates.
Missing primary IDs, missing artist shelf, mixed credits without native IDs,
or a related artist credited only as a guest may reduce coverage. No
additional top-song or song-related shelf calls. No credentials or hardcoded
artist/locale rules.

This continuation changes the YM adapter and its radio part, recommendation
evidence and related-track loader, the discovery provider-policy wrapper, offline radio and queue fixtures and this report.
Native playback, device acceptance and broader live recommendation quality
remain unverified; no launch, build, installation, commit or push.

Exact files for this bounded task:

- `lib/src/infrastructure/providers/providers.dart` and
  `lib/src/infrastructure/providers/ym_radio.dart`
- `lib/src/application/keyless_recommendations.dart`
- `app/lib/core/provider_policy/provider_policy.dart`
- `app/lib/features/recommendations/application/related_tracks.dart`
- `test/ym_radio_test.dart` and `app/test/related_tracks_test.dart`
- `docs/goals/08/README.md`

The loader/queue integration fixture caught the initial adapter lookup
failing to find the underlying adapter through the discovery policy wrapper. The corrected lookup uses the
wrapper's guarded radio capability; the focused loader suite passed all
nine tests. Existing unrelated worktree changes are preserved.
Next task: owner-approved live metadata and native playback quality
measurement using multiple public seed populations and queue continuity.

Final verification on the changed worktree: root `dart analyze` clean,
`dart test --reporter expanded` **192 passed, 0 failed**; app
`flutter analyze --no-pub` clean and
`flutter test --no-pub --reporter expanded` **537 passed, 2 platform
skips, 0 failed**. The focused app loader suite passed 9 tests.
`git diff --check` passed for tracked changes. No Python/runtime files
changed and no native/device or build verification was performed.

### Final native radio benchmark and anchor refinement

Owner examples of relevant peers: Reza Pishro, Hichkas, YAS, Ho3ein,
Shayea, God Poori, Tataloo. These are evaluation examples only, never
production constants or artist-to-artist rules. The owner explicitly
permitted public unofficial sources and did not want hardcoded similarity.
The existing SDK anonymous auth path does not append its browser auth API
key, does not consume account history, and no new credentials or bypass
were introduced. Public metadata may be incomplete or subjective.

A first live direct adapter run returned zero rows. In an independently
observed radio response the seed's structured first artist ID was absent;
the verified primary appeared as a co-credit in another row. Accept a
unique structured exact name/ID from any credit of the bounded first 50
radio rows, then independently confirm the artist detail name; this
identifies only the already verified lead and grants no guest affinity.
Prefer a verified canonical YM seed page over Y if both exist, still
requiring the first watch item to match seed ID, title and lead.
New targeted regressions cover that co-credit anchor and seed priority.
Count-only opt-in diagnostics identify gate failure without logging raw
artist names, URLs, or track IDs.

Final real anonymous adapter probe from public SEPAR (Shield), with
MusicBrainz-independent native radio: watch returned 50 rows, one unique
verified primary artist ID, 8 qualifying artist groups/16 candidates.
Ten recommendation rows were admitted into the adapter output in 2.56 s:
Mehrad Hidden & Reza Pishro — Rock A Chock; Fadaei — Menare (feat. Shapur);
Vinak — Beshmar; Hiphopologist & Ashkan Kagan — Boz; Ho3ein — Sobhone;
Shayea — Ghool; Poori — ALVEDA; Reza Pishro — 4:20 official track;
Fadaei — Perspolis; Reza Pishro — Rap Game. No Tech N9ne-led or US-rap
guest-drift rows in that output; three named peer examples appeared
without hardcoding. All have native canonical YM pages. These are real
adapter admissions, not a claim of actual queue playback or exhaustive
coverage. The ranking and selection remain dynamic and need owner
listening validation; the app and installed device were not launched.


## Owner-approved contextual queue and recommendation artwork continuation

Scope: Search (overview and expanded results) and artist track rows create
single-track related contexts. Artist Play All uses the current sorted and
filtered resolved track projection, excluding unavailable or possible-only
rows, and starts a closed queue. Album, library, playlist and explicit manual
collection playback retain their collection order and selected index and
start closed. The normal queue start defaults closed, while contextual
single-track and explicit Track Radio entry points select radio. Track Radio
on the active occurrence retains the player and pending manual additions,
replacing the old automatic context. Repeat, suppression after Clear, and
queue occurrence/epoch guards remain in force. Stopping with queue clear
returns to a fresh closed queue. No radio preference is persisted. Queue UI
shows the current related continuation and availability status without a
manual Autoplay switch.

Native YM watch rows preserve their observed thumbnail renditions with exact
provider page, native ID, dimensions, role and provenance on RelatedRecording.
Candidate admission retains that artwork on the MusicItem; exact metadata
search hits retain their observed artwork and local rows keep existing source
metadata. Optional playback discovery and the canonical artwork projection
remain responsible for enrichment, cache validation and fallback. Sparse
discovery results retain already observed artwork only for unchanged provider
pages. No new network request, recording identity association or provider
policy change is needed for the cover fix.

Files changed in this bounded continuation:

- `app/lib/features/playback/application/music_queue.dart`,
  `playback_controller.dart` and `presentation/queue_sheet.dart`
- `app/lib/features/discovery/presentation/detail_page.dart`,
  `app/lib/features/search/presentation/search_page.dart`,
  `search_result_sections.dart` and `app/lib/shared/widgets/music_tiles.dart`
- `app/lib/l10n/app_en.arb` and `app/lib/l10n/app_fa.arb`
- `lib/src/application/keyless_recommendations.dart` and
  `lib/src/infrastructure/providers/ym_radio.dart`
- `app/lib/features/recommendations/application/candidate_search.dart` and
  `related_tracks.dart`
- `test/ym_radio_test.dart`, `app/test/related_tracks_test.dart`,
  `autoplay_test.dart`, `playback_test.dart`, `widget_test.dart` and
  `library_context_widget_test.dart`
- This report.

Verification uses synthetic offline metadata, real application widget entry
points with fake playback backends, and the
existing queue progression and cancellation regressions. No native playback,
launch, installation, build, commit, push or release was performed by owner
instruction. Next task: owner native acceptance of the contextual entry
points and cover display, including actual related-track handoff.

Final verification on local worktree based on 7dfe243 (2026-12-23):

- Root `dart analyze`: clean; `dart test --reporter expanded`:
  **193 passed, 0 failed**.
- App `flutter gen-l10n` succeeded; `flutter analyze --no-pub`:
  clean; `flutter test --no-pub --reporter expanded`:
  **539 passed, 2 existing platform skips, 0 failed**.
- Focused artist/album widget and related-track artwork suite:
  **39 passed, 0 failed**. The artist test uses actual queue and playback
  controllers with simulated media. The search-result and personal-playlist
  tests use actual widget callbacks and queue state; the library saved-track
  test checks closed mode, filtered order and manual occurrences.
- After strengthening the radio-to-radio cancellation assertion, app
  analysis remained clean and the focused autoplay suite passed
  **11 tests, 0 failed**, including radio-to-closed and radio-to-radio
  transitions while the related request is in flight.
- `git diff --check` passed. Initial localization description and test
  fixture failures were corrected before final verification. All
  previously existing worktree changes were preserved. No Python runtime
  files were changed. Native device and actual audible handoff/cover
  observations remain pending; no build was requested or performed.

### Automatic personalized Home (2026-12-23)
Owner tested the contextual Autoplay and liked the queue recommendations,
then requested that the empty-search landing become a real music home,
not a manual Discover/Generate tool. Implemented directly without Codex.

- SearchHome now displays listen-again tracks or saved library tracks
  immediately, automatic personal taste shelves, fresh related artists
  from native validated YM artist IDs, recent searches/views, and regional
  charts at the bottom. A recommendation track tap uses related-track
  radio; library shelf playback preserves the closed collection. Charts
  are metadata-only and hand off to search, never invent a playable URL.
- The local taste plan ranks primary artists using qualified recorded
  listening duration, recency and saved tracks. Up to eight distinct
  anchors are considered; at most four recommendation requests per fill,
  one at a time with pacing and cancellation. Provider-confirmed related
  artist evidence can skip redundant anchors, and independent tastes
  remain separate; related shelves merge only with corroborating shared
  or reciprocal artists. Headings identify real seed artists instead of
  fabricating genre labels where history lacks verified genre metadata.
  No artist names or predetermined genre classes are hardcoded.
- Session-local cache keyed by source recording and provider policy (30
  minutes for populated results; short empty-result cooldown) supplies
  shelves immediately on revisit; new data arrives incrementally. Pull
  refresh may invalidate it. History changes/provider changes cancel
  obsolete publication. No search history/profile/account is sent to
  third parties; the existing public recommendation loader receives only
  the selected public track anchors. Library-only private files cannot
  become online seeds. Regional chart uses device locale, not GPS or IP,
  with an optional region picker and clearly identified global fallback.
- Unit and widget fixtures exercise two distinct tastes, actual overlap
  grouping, new artist reference validation, disabled providers,
  automatic request scheduling, session cache reuse, and actual Home
  layout without Generate; existing navigation and localization tests
  remain passing. No claim of audio playback or native visual acceptance.
  Full Flutter suite 543 passed (2 existing platform skips); Dart core
  193 passed. No commit, push, or app launch in this continuation.

### Home expansion and artist-profile artwork
The owner liked the new Home layout, requested profile photos on Discover
New Artists, and a dedicated View More page for each personal feed.
Native YM related-artist shelves already contain profile thumbnail metadata;
the radio adapter now carries the exact artist URL and its own observed
artistProfile images separately from track artwork. The application
only attaches images matching that artist's canonical YM page/provider/
role; no album art substituted or identity merged. A real public SEPAR
probe returned nine rows, all with correctly anchored profile images
(Mehrad Hidden, Fadaei, Hiphopologist, Vinak, Shayea, Ho3ein, Reza Pishro).

Home preview stays compact (up to six per shelf). View More opens the
complete current list and automatically requests additional related
recordings using the original verified public seed and bounded initial
related anchors, excluding seed and items already shown. Subsequent Load
More supports a bounded eight requests / 50 rows with provider pacing,
cancellation, duplicate rejection and no recursively drifting seed chain.
Discover Artists can similarly expand from the verified related tracks;
saved/recent and regional charts have full-list views when more entries
are available. Charts still hand off to search. Closed library queue
semantics and contextual radio playback stay intact.

Targeted tests verify correct native profile provenance, rejection of
a track image on an artist, Home's real View More navigation and a new
distinct recommendation arriving automatically. Dart and Flutter
analysis clean and core tests 193 passed; the complete Flutter suite
is being checked independently. No launch, commit, push, or native
playback in this continuation.

### Goal 8 final verification and service-change diagnostics (2026-12-23)

Owner manually tested the improved queue recommendations, contextual
Autoplay and artist Play All, automatic Home, profile artwork and View More
on macOS, and reported satisfaction with current behavior. Goal 8 feature
scope is accepted; Goal 9 retains release and broader platform checks.

**Fast local regression** (no internet):
```sh
bash app/tool/check_recommendations.sh
```

**Live public provider contracts**, on demand, with no keys:
```sh
bash app/tool/check_recommendations.sh --live-only
# Or both offline and live checks:
bash app/tool/check_recommendations.sh --live
```

The live tests in `test/live_recommendation_contract_test.dart` are disabled
unless `TUNEHUB_LIVE_RECOMMENDATIONS=1`. They exercise fixed public seeds
and independently report anonymous YM watch radio and artist shelves,
the production radio adapter including profile artwork and diversity, YM
identity search, MusicBrainz recording identity, ListenBrainz batch/artist
radio and both similarity algorithms, Wikidata P434, iTunes catalogue, and
regional/global charts. There is no user account/history or actual audio
playback. A host that refuses/fails a request is not retried by the raw
contract tests. No TLS bypass. Live results can legitimately vary; tests
assert contract invariants and nonempty stable benchmark coverage rather
than exact artist recommendation lists.

Failure guide:
- NETWORK TLS / SOCKET / TIMEOUT or UPSTREAM HTTP: external availability
  or transport issue; do not weaken access/security checks. Retry later.
- SCHEMA: response arrived but expected fields/types are absent; inspect
  the upstream parser, SDK version or response contract.
- IDENTITY / COVERAGE: seed mapping or actual data coverage changed; confirm
  source availability and fixture suitability before relaxing admission.
- APP: production normalization/dedup/artwork invariant failed despite
  provider metadata; debug adapter integration.

Actual run: 9 of 12 live contracts passed, including all three YM checks,
MusicBrainz, ListenBrainz recording batch, Wikidata, Apple catalogue, and
both charts. Three ListenBrainz checks reported TLS certificate failures
(two attempted hosts, one follow-up skipped by host backoff), not an
identified parser regression. This is expected intermittent upstream
behavior; do not claim all live sources are available. Offline fallback
and provider guards remain tested. No app launch, commit/push or release
in this diagnostic continuation.
