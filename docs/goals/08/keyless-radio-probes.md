# Keyless radio endpoint probe — 2026-12-23

Primary API documentation: https://listenbrainz.readthedocs.io/en/latest/users/api/core.html#radio
and https://listenbrainz.readthedocs.io/en/latest/users/api/metadata.html.
Anonymous, HTTPS, default certificate verification, no cookie/key, published song identifiers only.

- GET `https://api.listenbrainz.org/1/lb-radio/tags?tag=persian+hip+hop&count=10&pop_begin=0&pop_end=100`: HTTP 200, ten recording MBIDs. First two are `24851d97-b6cd-49e7-9076-9eb198bc11bc` (Reza Rozim feat. Saeed Majazi — Joft) and `4a3d0149-0a8b-459c-8159-20575c21e297` (Reza Rozim feat. Nefrat-0 51 & Hesam Jebreili — KhazoOn).
- GET same endpoint with `tag=turkish+pop`: HTTP 200, ten recording MBIDs. First two `a07117ff-2a89-4257-9e3c-81d7831ce004` (Derya Yıldırım & Grup Şimşek — Seni Hala) and `cee28b65-bfd4-4e0a-83ef-b07255361b3a` (same artist — Bir Kardeşim). This is tag-based discovery, not acoustic similarity; diversify and label accordingly.
- GET `https://api.listenbrainz.org/1/metadata/recording/?recording_mbids=<comma-separated MBIDs>&inc=artist+tag`: HTTP 200 for a batch of six requested IDs. JSON is a **map keyed by recording MBID**. Entries include `recording.name`, `recording.length`, `recording.url_rels` array of {type,url}, `artist.name`, `artist.artists[]` (artist_mbid, name, area), and `tag.recording`, `tag.artist`, `tag.release_group` arrays of {tag,count,etc}. Joft and KhazoOn have explicit recording links to YT, YTM, SC and Spotify; two Turkish results have explicit Spotify track links. The specific Sezen Aksu Gülümse MBID (13d3aae6-8fb5-42b3-bfdb-7d2701113e5d) has artist tag "turkish", release-group tag "pop", no recording tags or URL relations. SEPAR (df9398c3-b0f3-4623-a83e-cbd800230208) missing from batch. A different batch request timed out. Do not use broad geography alone or arbitrary generic tags as direct relatedness.
- This batch metadata API can replace per-MBID calls for candidates when exact requested MBID, title/credit and explicit allowed streaming URL relations validate; preserves strict identity and speeds coverage. Official metadata *lookup* endpoint requires a token and MUST NOT be used.
- These are sample tag queries, not proof that every actual seed has the required tags or playable mapping. No live user history was sent.

## Artist radio and catalogue coverage

- GET `/1/lb-radio/artist/635e2a34-a566-47c4-b61d-fa5d203856aa?mode=easy&max_similar_artists=4&max_recordings_per_artist=3&pop_begin=0&pop_end=100` HTTP 200: 12 recordings across Sezen Aksu, Cem Karaca, Ajda Pekkan and Sertab Erener. This is behavior-derived **artist** association; potentially fills a gap when exact track-to-track similarity is empty.
- Same request for Reza Rozim (5863e0c6-6e13-453b-91ac-27b5a2e69f53) HTTP 200, two same-artist recordings, no other artists. Label as same artist, not cross-artist association. Verify distinct candidate recording IDs and exact available pages using batch metadata.
- The documented iTunes Search API returned 200 (US storefront: Ebi/Shab and Googoosh/Man Amadeh-Am; TR: Tarkan/Şımarık, Sezen Aksu/Gülümse). Mixed false positives and transliterations: Googoosh included a Fariborz Lachini piano cover; Tarkan included unrelated Chris Brown; several Ebi titles contained “Shab”. Apple Search results are catalogue, NOT similarities and usually lack a supported playable provider link. Do not automatically map catalogue results by fuzzy title or use promotional preview/artwork outside Apple's terms. Apple Music API is token-required and must not be added.

A follow-up batch of 16 radio candidate MBIDs had metadata for 14; only three
had explicit links on the supported hosts (two Reza Rozim recordings and one
Arash feat. Ebi recording with two competing Spotify URLs). All twelve Sezen
Aksu radio candidate IDs returned no supported explicit URL from the metadata
batch. Therefore artist-radio recall alone is not playback coverage. Do not
report twelve playable songs or auto-promote unverified suggestions. A second
safe mapping stage can be evaluated separately; until then abstain.

The documented Labs `spotify-id-from-mbid` endpoint was also tested: for Sertab
Erener — Aşk it returned one Spotify ID, but Sezen Aksu — Tutuklu and Siavash
Ghomayshi — Naameh returned no IDs. The endpoint describes a metadata-based
attempt to match, not an exact recording relationship or a guaranteed verified
recording, and provides no duration/ISRC verification. Do not silently use it
as an exact autoplay source; weak mappings could instead be displayed as
explicit manual search suggestions if needed.

A separate documented Labs endpoint `/recording-search/json?query=<artist + song>`
returned HTTP 200 for all four public samples: Ebi Shab (exact title/artist
plus three similarly named songs), Sezen Aksu Gülümse (one exact row),
Reza Pishro SEPAR (SEPAR (Shield), credited Reza Pishro, Tech N9ne & Yas),
Queen Bohemian Rhapsody (one exact credit plus nine covers/unrelated credits).
Search is explicitly fuzzy and does not return duration; do not accept the
first result. An independently matched exact title and credit, known
duration within 2s or exact canonical streaming page, and unique candidate
among returned records could be used only as a recommendation seed (not a
persistent identity assertion). Avoid this fallback for explicit access
denial/429 or local-private tracks. Verify via public batch metadata; if
missing or ambiguous abstain.

## Owner test: SEPAR and primary artist fallback

On 2026-12-23 the owner played a Pishro track, cleared the queue and enabled
Autoplay; three Pishro tracks appeared. The native UI subsequently showed
SEPAR (Shield) on-device with Reza Pishro, Tech N9ne, and Persian-script Yas
credit. Source cache isn't required for online queue admission; local
library/history candidates can coexist even when online data is absent.
The exact SEPAR metadata/direct association was previously sparse. Its
collaboration is a useful primary-artist and alias regression case.

Public live probes (no keys):
- Wikidata `wbsearchentities` exact English label Reza Pishro yielded Q6411090
  and a distinct discography item; `wbgetentities` returned P434
  27de4f0c-3b95-41e1-a49e-4d1cb864c3d3, human, rapper, artist ID P1902
  0u4qrFczDmAsJesHPgbnru; no P136 genre. [Official Wikibase API](https://www.mediawiki.org/wiki/Wikibase/API).
- ListenBrainz Artist Metadata with `inc=tag`, exact MBID, HTTP 200:
  positive tags hip hop, persian pop, **persian rap** (each count 1).
  Prefer specific rap/hip-hop genre over broad regional pop when both
  attested, and match artist-specific tags by MBID; no inferred genre
  from locale. Official artist radio HTTP 200, only three same-artist
  candidates; no actual cross-artist relation in that response.
- MusicBrainz artist search returned 503. An independent LB request hit
  TLS hostname mismatch; subsequent normal verified HTTPS succeeded.
  Do not disable verification or circumvent refusals.

## Native acceptance and relevance feedback (2026-12-23)

The owner reported little perceived musical relationship between Reza Pishro
and Reza Rozim. This validates the distinction between tag-only discovery and
track/artist association. Proposed next decision: keep weak shared-genre
recommendations in explicit Discover (or an explicit wider-discovery mode),
not the default automatic playback queue. Prioritize co-listening, verified
co-credits/collaborations, and genuinely related artist evidence; measure
cross-primary-artist diversity and listening quality. No artist names should
be hardcoded as related.

Native trace later confirmed a public attached seed with four eligible
provider links. First attempt saw TLS HandshakeException on MusicBrainz URL
lookup and ListenBrainz artist metadata; local fallback admitted five.
Another attempt returned five remote candidates and five total queue
admissions; a later refill hit TLS failures and admitted zero. Normal curl
independently reproduced intermittent certificate hostname mismatch for
ListenBrainz hosts, sometimes serving CN=*.musicbrainz.org on normal IPv4
and IPv6. Other attempts succeeded without changing network settings. No
TLS bypass or alternative hostname workaround is permitted.

## Relevance redesign: 2026-12-23

Owner clarified that the Reza Rozim suggestions are weak even within Persian
rap, and requested a substantially better system. Treat genre-only agreement
as discovery, not automatic queue evidence; popularity is a secondary
confidence/ranking signal, never a proof of similarity. Do not hardcode
artist names or favorite tracks.

Further public API evaluation:
- Labs artist-credit-from-artist-mbid for Reza Pishro produced nine artist credit
  IDs, but no credit names or recording/provider URLs. Insufficient alone.
- Official MusicBrainz recording and release-group browse were intermittently
  unavailable (TLS EOF/HTTP 503), so do not assume complete catalogue.
- ListenBrainz documented top-recordings-for-artist returned HTTP 401 in
  anonymous probes; excluded (no token or workaround).
- Documented datasets.listenbrainz.org similar-artist-selector returned HTTP
  500 for Pishro, Yas, Sezen Aksu, and Nine Inch Nails; not deployed.
- Public Wikidata P175 co-performer graph query for Q6411090 returned zero rows.
  ListenBrainz public playlist search hit normal TLS hostname mismatch.
- Deezer community publicly discussed planned cessation of anonymous API access
  in January 2027; platform access and terms are uncertain, so not adopted.
- MLHD similarity documented in Labs, but host had intermittent TLS EOF and
  certificate mismatch while retrieving the available algorithm options.
  It may be useful for older recordings if stable and verified, not a claim
  of improved new Iranian-track coverage.

Benchmark criteria for the next implementation: top-five actual relationship
evidence, primary-artist diversity, source-page validity, independently
confirmed playback, queue continuity and honest abstention when information
is insufficient. Compare local private listening-derived affinity without
upload and public recording/artist/co-credit sources separately.
