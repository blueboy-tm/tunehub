# TuneHub — Visual direction

Status: owner-approved mood and visual direction for Goal 6.1 (December 15,
2026). Implementation tokens below are an initial design baseline; validate
contrast, rendering and density in 6.2. Do not treat the reference screenshot
as a UX specification. The approved interaction contracts are in
[Goal 6](../goals/06/README.md). [Asset inventory](assets.md) is authoritative
for logo files and provenance.

## Reference and brand intent

Owner supplied an atmospheric, dark music dashboard mockup (1672 × 941 WebP,
filename ChatGPT Image Dec 15, 2026, 02_38_32 AM-2.webp, SHA-256
151609a62353fb83387a990bbc19b7950e6841b72d71765ca6f6fed0ef36be34).
The image itself is not bundled; its fictional artist content/layout and
numbers are not product data or required UX. Owner explicitly said it is a
color/mood reference only. Do not reproduce its exact dashboard, text, artist
imagery, source badges, statistics, right-side technical panels or unavailable
actions. No fabricated popularity, followers, account/avatar, download,
library/queue or recommendation controls. TuneHub Wave Concept 02 is the
actual app brand; the screenshot's waveform wordmark is not the logo master.

Intent: premium, music-first, atmospheric, independent and source-aware.
Night/navy foundation; restrained violet/magenta/cyan aurora light; clear
artwork, strong typography, calm surfaces and generous visual hierarchy.
Data-rich where useful, never a developer dashboard. Everyday actions
remain simple; power-user detail is accessible on demand.

## Color tokens

Exact supplied Wave brand colors: night #101426, cyan #13CCFF,
blue #2860EF, violet #7336DB, magenta #E736A6. Use them for the logo and
brand accents; do not recolor the logo. The SVG contains its own gradients.
The remaining values below are proposed semantic UI tokens inspired by the
image, not claims of exact pixel sampling. Use central ThemeData/ColorScheme
and a narrowly scoped ThemeExtension where needed; no per-widget hex scatter.

| Role | Dark (primary design) | Light |
| --- | --- | --- |
| canvas | #101426 | #F7F8FC |
| surface | #1A2038 | #FFFFFF |
| raised surface / sheet | #232A44 | #EEF0F8 |
| outline / divider | #3A415D | #D5D9E7 |
| primary text | #F4F4FD | #15172A |
| secondary text | #A8AEC4 | #4F5872 |
| primary action fill | #7336DB | #6034B6 |
| on primary | #FFFFFF | #FFFFFF |
| accent on surface | #B18AFF | #6034B6 |
| focus / information | #79DFFF | #1559B8 |
| success text/icon | #5FDC9B | #167344 |
| warning text/icon | #F5C378 | #875000 |
| error text/icon | #FF9CA9 | #B3263B |

Accent gradient: cyan #13CCFF → blue #2860EF → violet #7336DB →
magenta #E736A6, same color family as supplied mark. Use subtly in
hero backgrounds, selected navigation accents, logo and primary playback
emphasis. For a text-bearing gradient, use a darkened fill/scrim and validate
contrast at every stop; the raw brand gradient is not an accessible
button background. Default to a solid accessible primary fill.
Avoid luminous edges on every card, rainbow icon tinting, red/green-only
state distinctions and low-contrast text over glass. Status requires
label/icon as appropriate, independent of provider color. Light theme uses
clean pale surfaces, restrained lavender accents and independent contrast;
not inversion of dark artwork or white lettering on bright cards.
Preserve system/light/dark preference.

## Components, spacing and motion

- Use a 4 logical-pixel spacing scale (4, 8, 12, 16, 24, 32, 48).
  Refined radii: 12 compact controls, 16 rows/cards, 24 sheets/panels,
  24 large hero; capsule for compact chips. Adjust to platform/density.
  Controls maintain at least 48×48 logical-pixel touch target even when glyphs
  are smaller; desktop pointer layouts may be denser with keyboard semantics.
- Matte base, elevated tonal panels, thin low-contrast dividers. Limited
  frosted/glass effects only for deliberate overlays, sheets or player
  surfaces with opaque fallback. No per-row backdrop filters or always-on
  blur/glow animations. Bounded shadows and scrims.
- Artwork dominates artist/album and Now Playing; maintain correct entity
  and role, aspect ratio and fixed placeholder size, validated cache and
  decode-size limits. Track and album covers square; hero artist crop uses
  safe subject positioning, foreground text on a stable scrim. Never upscale
  low-res art aggressively or stretch. Dynamic artwork accent optional per
  session; clamp color/luminance for readability; fallback to brand night.
  Keep UI accent identity distinct from provider mark colors.
- Typography: clean modern sans-serif hierarchy, not tied to screenshot
  typeface. Start with Flutter platform fonts and tested script fallback;
  evaluate a licensed bundled family only if needed, document license and
  font file/coverage before adding. Cover English/Persian and approved
  Turkish/Arabic/Spanish/French/German/Russian locales (proposed for deferred
  6.1A.3 before release); preserve
  joined Arabic/Persian glyphs, diacritics, Cyrillic, mixed-direction titles.
  Suggested logical sizes 28–32 display, 22–24 page, 18 section, 14–16 body,
  12–13 secondary. Support text scaling, line wrapping and long names;
  tabular digits for time/quality where supported. Don't globally uppercase
  translations or force tracking on connected scripts. Wordmarks outlined
  in supplied vectors, not dependent on installed fonts.
- Owner requested a more premium visual finish: use pinned Phosphor Icons 3.0.1 (FuncCloud fork)
  regular outlines and filled active/playback variants, centralized in AppIcons. Play, pause, retry, stop and seek recognizable.
  Provider marks are separate assets, not approximated generic media glyphs.
  See [assets](assets.md).
- Motion: 120–180 ms micro feedback, 180–250 ms sheets/selection,
  250–350 ms larger transitions as starting ranges. Follow system reduced
  motion; no endless decorative animations. Hero artwork transition uses
  stable identity and no new player or artwork network operation. Loading
  shows honest state, stable geometry and modest motion; no fake progress.

## Responsive screen contracts

Suggested initial width ranges: compact <600, medium 600–1023, expanded
>=1024 logical pixels; verify against actual content, text scale and window
constraints rather than assuming device type. Optional right Now Playing
panel only where sufficient width remains (e.g. >=1280); collapsible, never
mandatory technical status. RTL mirrors navigation/content as appropriate,
not logos or media transport/time semantics. Support keyboard focus,
shortcuts, safe areas, resizable desktop and tablet landscape. Do not
introduce fake screens or change playback lifecycle to implement layout.

- Home: real recent views, inviting empty state/search; no fictional feed.
- Search: focused search, history, categories, shared sort, incremental
  result rows with fixed covers and stable scroll. Status collapsed unless
  useful. Artist local search, sort and release tabs work together.
- Artist: large accurate artwork/header; compact on scroll, tracks list,
  releases grid, available source marks. Album: square cover, native order
  tracklist, optional sort. Track: relevant metadata, source/possible
  versions and explicit play/details. Do not invent listener counts,
  popularity, credits or full catalog coverage.
- Player: compact persistent mini player/mobile, desktop bottom bar,
  expanded Now Playing with hero cover or video, primary transport,
  timeline and actual source/quality/Music–Video controls. Show selected
  source and status, not just color. No next/previous/queue until Goal 8.
  Source/quality sheets or anchored desktop popovers distinguish active,
  ready, checking, unavailable and possible versions. Maintain old session
  during staged switching; follow 6.6–6.9 behavior, not screenshot.
- Settings: grouped user-facing choices, icon plus label, source roles and
  priority, locale native names, cache, engine status, advanced diagnostics.
  Technical details are not persistent sidebars. Use OS-native media
  notifications/lock screen. Background video sound is required in 6.8.

## Implementation and verification

6.2 creates shared tokens, components, logo/provider presentation and
responsive shell after 6.1A.1–2; additional locale files are deferred to Goal 9. Do not install arbitrary fonts or new UI
libraries before inspecting existing dependencies. Use local assets; choose
a compatible pinned SVG renderer if needed, test it on targets, review lock
and licenses. Include actual loading/partial/error/empty/disabled/focus/
pressed/selected/RTL/large-text states in previews; create screen-level
wireframes or widget previews in each scoped UI task. Record design
deviations and accessibility fixes; owner reviews material visual choices.
Target WCAG AA text contrast (4.5:1 normal, 3:1 large) and 3:1 relevant
control/focus boundaries; test actual composite over artwork and gradients.
Verify contrast, input/keyboard, screen reader names, reduced motion and
raster/vector rendering, widget tests and native performance. No claims of
native support without observed tests.
