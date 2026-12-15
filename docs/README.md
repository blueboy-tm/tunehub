# TuneHub documentation

Start here. The current development baseline is Goal 5 merged into master
(c3985a1). The roadmap and active technical contracts take precedence over
old phase proposals. Read AGENTS.md at repository root before implementing.

## Plans
- [Roadmap and status](ROADMAP.md)
- [Goal 6 implementation specification](goals/06/README.md)
- [Goals 7–9](goals/07-09.md)
- [Visual direction](design/visual-direction.md) and [brand assets/provenance](design/assets.md)

## Build and release operations
- [Build, update and release guide](BUILD-AND-UPDATE.md): fresh checkout, platform builds, manual engine publication and troubleshooting.

## Current architecture and operational contracts
- [Architecture overview](architecture/OVERVIEW.md)
- [Playback](architecture/PLAYBACK-V1.md), [mobile background audio](architecture/MOBILE-BACKGROUND-AUDIO.md), [extraction errors](architecture/EXTRACTION-ERRORS.md)
- [Desktop extraction/build reference](architecture/MEDIA-EXTRACTION.md)
- [Android V8](architecture/ANDROID-V8-RUNTIME.md), [process/IPC](architecture/ANDROID-EXTRACTION-PROCESS.md), [ABI packaging](architecture/ANDROID-ABI-PACKAGING.md)
- [iOS WebKit runtime and TLS](architecture/IOS-JSC-RUNTIME.md)
- [Engine updates](architecture/ENGINE-UPDATES.md), [release pipeline](architecture/ENGINE-RELEASE-PIPELINE.md), [modular packaging](architecture/MODULAR-ENGINE-PACKAGING.md)
- [Desktop trust](architecture/DESKTOP-SIGNED-RUNTIME.md), [downloader](architecture/DESKTOP-RUNTIME-DOWNLOADER.md), [automatic updates](architecture/DESKTOP-AUTOMATIC-UPDATES.md)
- [Android standalone trust](architecture/ANDROID-MODULAR-ENGINE.md), [automatic reload](architecture/ANDROID-AUTOMATIC-UPDATES.md)

## Historical evidence and specialized notes

[Goal 4.4 investigation](goal4.4/INVESTIGATION.md) and
[final verification](goal4.4/4.4.7-FINAL-VERIFICATION.md), related reports and
probe are retained because identity and catalog edge cases are regression
evidence. Their status/date refers to the investigated commit, not master today.

Other architecture phase documents include useful preparation/smoke and
benchmark details. Historical QuickJS experiments, old iOS modular proposals,
pre-V8 profiling and simulator AudioUnit investigations do not define the
current runtime or release gate. Consult the active documents above first;
do not execute obsolete runtime preparation or implement historical proposals.
The latest committed runtime.lock.json and build scripts are authoritative
for pins and platform requirements.

Removed five duplicate superseded QuickJS redirect stubs; their contents
remain available at [Goal 5 baseline](https://github.com/blueboy-tm/tunehub/tree/c3985a13560b8b13a4ea6fd82cd47b3511c416ca/docs/architecture).
Current Android and iOS guides replace them. Unique investigation evidence
and technical contracts are retained rather than deleting useful history.
