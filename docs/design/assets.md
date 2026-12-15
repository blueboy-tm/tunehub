# TuneHub — Brand assets and provenance

Branding setup for Goal 6.1. No UI/Dart/native launcher change in this
preparation. The assets are local, not fetched by the app at runtime.
Read [visual direction](visual-direction.md) before using them.

## TuneHub

Source: owner-uploaded TuneHub_Brand_Kit_Wave(1).zip, Wave (Concept 02),
SHA-256 4c29cbb8a8e4cbb53a0cfa87ced4d7f29544700ae64ea478f29e9fbb7bef9a8c.
Its README describes a constructed vector play/waveform/orbit mark,
outlined wordmarks, transparent PNG/WebP exports and native launcher
inputs. Imported eleven original SVG masters byte-for-byte. The Git blob
IDs below were computed from the ZIP bytes and verified against the
repository tree. No invented asset or substitute waveform mark.

Path: app/assets/branding/tunehub/svg/

| File | Purpose | Original Git blob SHA-1 |
| --- | --- | --- |
| mark-color.svg | compact app identity | e3dacaf8a4d498b903a5fb9e5bd58bd8e1a31c3f |
| mark-black.svg | dark monochrome mark | ba9b9d6893ac1aaba9ac133a98061ca76806a940 |
| mark-white.svg | light monochrome mark | 4b55e66721fca724507814ef5824fb21b8603e48 |
| logo-dark.svg | light lettering on dark background | 2e70d51f1ea4113517ccd7f313df167e57a6778b |
| logo-light.svg | dark lettering on light background | a71b099e7fe0fe532657409306c7e8bb27203b15 |
| logo-mono-black.svg | monochrome wordmark | dc0e6ff175671f096116ded4e697b9bd83142ec4 |
| logo-mono-white.svg | monochrome wordmark | c93828b5d025e9756dd9cf2dabf18683009cd362 |
| app-icon.svg | rounded desktop/generic icon master | dc9fc535b3bdfe50839f0091b320dded767faa6c |
| ios-app-icon.svg | opaque square iOS master | c3d3048a90406a13c8bb9f8be8e320f9d6993c63 |
| android-adaptive-background.svg | opaque adaptive background | c7c5b875f2a3b7111dd397ced2d7a9c5d444eced |
| android-adaptive-foreground.svg | adaptive foreground | 8eed326560b0ce73baf5f6ea2ddc56f5e9f0ad6e |

The original archive also contains tagline wordmarks, preview, raster
size variants, ICO/favicons and platform-specific PNGs. Those additional
exports and the original ZIP are not committed by this preparation;
use the owner archive when needed for native icon integration or additional
export formats. Do not pretend the complete 134-file kit was imported.
SVG masters are sufficient for starting UI development. Do not recreate
the wordmark via text, mirror it for RTL, recolor gradients or alter aspect
ratio. Use appropriate variant, clear space, accessible name and size.
The native launchers use the supplied exports from the ZIP identified above.
Android uses the kit's legacy PNGs and density-specific adaptive layers for
API 26 and up, with a foreground inset to keep the orbit inside the 66 dp
safe zone. iOS uses the opaque square exports at matching sizes and
`sips -z <pixels> <pixels>` on the 1024 px iOS export for the remaining
catalog slots. macOS uses the rounded desktop PNGs, and Windows consumes the
desktop ICO through the existing resource. The Linux bundle carries the
256 px desktop PNG and a desktop entry under `share/`. A system installer
can register those files in the standard icon and applications directories
and put the `tunehub` executable on PATH. The portable GTK window loads its
bundled icon.

## Provider vectors

Path: app/assets/branding/providers/<provider>/icon.svg
Four recognizable vectors based on Simple Icons
tag 15.0.0, with upstream CC0 license in
[LICENSE-simple-icons.md](../../app/assets/branding/providers/LICENSE-simple-icons.md).
These are third-party vector representations, not downloads certified by
each provider or approval for commercial/app-store distribution. Trademark
and provider terms still apply; CC0 does not grant trademark permission.
Record official replacements, variants, applicable rights and review before
shipping where required. No provider asset may imply endorsement, API
partnership or account connection.

| Provider key | Directory | Upstream vector | Original monochrome Git blob |
| --- | --- | --- | --- |
| Y | youtube | [youtube.svg](https://github.com/simple-icons/simple-icons/blob/15.0.0/icons/youtube.svg) | 0492366a2be42c6f0372a64b8c6f4f6b2cb660f7 |
| YM | youtube_music | [youtubemusic.svg](https://github.com/simple-icons/simple-icons/blob/15.0.0/icons/youtubemusic.svg) | d3225210bb4693afb06f42dc611c30d1373757f4 |
| Spotify | spotify | [spotify.svg](https://github.com/simple-icons/simple-icons/blob/15.0.0/icons/spotify.svg) | 8d4d095f32a0e17feb002b2680931715239a3229 |
| SC | soundcloud | [soundcloud.svg](https://github.com/simple-icons/simple-icons/blob/15.0.0/icons/soundcloud.svg) | d964cc3df29b7a88c2d7c281430d944bf54a1eaf |

Use actual provider enum/ID mapping from code (verify the Spotify key;
the table names are documentation, not a new domain model). These
development vectors are candidate brand marks; do not label them official
brand kits. Prefer approved official assets/colorways if terms or newer
branding require them. Before public distribution review:
- YouTube / YouTube Music: https://developers.google.com/youtube/terms/branding-guidelines
  and product-specific brand resources. Keep correct product distinctions,
  clear space/minimum size, avoid prominent or modified YouTube branding.
- Spotify: https://developer.spotify.com/documentation/design
  (official logo/icon downloads, acceptable colorways, clear space, minimum
  sizes). The guide specifies 21 px minimum standalone icon and 70 px
  full logo in digital contexts. Use full identity where space allows;
  use permitted monochrome variants on colored surfaces.
- SoundCloud: https://developers.soundcloud.com/docs/api/buttons-logos.html
  and https://developers.soundcloud.com/docs/api/terms-of-use
  (attribution and trademark rules).

These references guide asset use; they do not establish permission for
TuneHub's unofficial provider access or authorize media redistribution.
Owner requests recognizable red YouTube/YM, green Spotify and orange SoundCloud
candidate colorways with contrast-adjusted light/dark variants. Disabled marks
are muted and separately labeled. YouTube and YouTube Music retain the original
vector geometry with opaque white play triangles and a white YouTube Music
ring; only the red region is mapped to the existing theme or disabled tint.
The original monochrome source blobs are listed above for provenance.
Official-brand approval remains a release gate.
No generated approximation of a service logo, no distortion, stretching,
rotation, arbitrary gradient recoloring, busy artwork overlay or logo
as part of TuneHub's own brand. Use permitted colorway and adequate
contrast/clear space; use readable provider text if the available asset
or size is unsuitable. Distinguish YM from Y explicitly where ambiguity
is possible. Provider wordmark variants are not yet vendored.

## Shared UI asset contract (implement in 6.2)

Central presentation mapping (suggested AppBrand/ProviderBrand,
TuneHubLogo, ProviderIcon/ProviderBadge, SourceAvailabilityChip). Use
actual provider key and typed availability state; one mapping, no repeated
asset paths or text abbreviations spread through pages. Keep assets out
of domain logic. Compact search/catalog rows, verified source marks,
player source indicators and filters can use icon-first presentation
with semantic accessible label, desktop tooltip and enough size.
Source selector, Possible Sources, Settings, provider management and
explanation surfaces should use logo plus full name when useful.
Status labels/icons separately convey metadata-only, verified identity,
ready/checking/unavailable/active and disabled; color/logo never proves
playability. Spotify remains metadata-only. Disabled provider does not
trigger network work; missing assets fall back to readable localized
presentation (provider names themselves are brands).
No external network-loaded logos; no runtime provider icon download.

Declare only runtime-used assets in app/pubspec.yaml in the 6.2
implementation; do not bundle every raster variant or this license doc
as a decoded image. Use a compatible pinned SVG renderer after inspecting
the SDK and dependency lock; review licenses and test gradients/outlined
paths and monochrome fills. Do not change dependencies or launcher
manifests in this documentation/asset preparation. Add widget/asset
existence/semantics tests and native visual smoke. Include relevant
third-party license notices with the distribution. Record asset approval
and any required official replacements in Goal 9 release review.
