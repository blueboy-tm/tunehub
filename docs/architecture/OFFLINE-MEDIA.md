# Offline media and queue recovery

## Provider authorization

The composition root injects provider catalogs through `MusicApp.offlineCatalogs`. A catalog must verify the
right to save the selected rendition and supply one complete, DRM-free local
audio file or self-contained video file with its audio. Playback extraction
formats, manifests, cookies and signed relay URLs are never download grants.
Spotify remains metadata only. The shipped adapters currently provide no
offline grants. An adapter with documented download authorization and a
verified delivery path is required before end users can download from it.

## Storage and offline playback

Offline files live under application support, separately from saved references
and disposable caches. A bounded transfer writes media and a versioned
manifest to hidden staging, rechecks authorization and publishes the complete
directory atomically. The manifest contains a public track reference, variant
ID, container, media kind and byte count. It never holds a transport URL or
credentials. Cancellation discards staging and retry requests a fresh grant.
The current manager runs one download at a time and exposes progress,
cancellation, retry, and deletion of individual versions.

Playback uses an isolated file-only native backend with a fixed demuxer for
the authorized container. It stages local quality swaps muted and uses the
existing playback controller and media session. Native validation is
required on each target. Connectivity combines OS interface availability with bounded HTTPS HEAD
checks to enabled providers’ public hosts. Two failed rounds behind an
assigned interface trigger offline browsing. A successful TLS response
restores normal browsing. Probes carry no track references, credentials or
cookies and follow no redirects. This measures reachability to enabled
provider hosts. Native transitions and captive-portal behavior require
device verification.

## Possible Sources

The default remains verified-only. The persisted queue opt-in allows up to
three enabled, identity-scoped possible sources per occurrence, after
verified sources are exhausted. Possible playback uses its own native ID,
title and artist credits and is labeled unverified. It makes no canonical
identity writes. Failed occurrences are excluded within the recovery chain.
