# TuneHub documentation

Start here. Choose the guide for your task. The
[roadmap](ROADMAP.md), active technical contracts and committed source take
precedence over historical phase proposals. Read
[AGENTS.md](../AGENTS.md) before making implementation changes.

## Start here

| I want to… | Read |
| --- | --- |
| Clone, update or build the app | [Build, update and release guide](BUILD-AND-UPDATE.md) |
| Prepare Android, build an APK or fix a stale runtime | [Android build instructions](BUILD-AND-UPDATE.md#3-android-prepare-python-and-build-the-native-bridge) |
| Update yt-dlp and publish a signed engine | [Engine workflow instructions](BUILD-AND-UPDATE.md#6-update-yt-dlp-via-github-actions-recommended-publication-path) |
| Understand project structure | [Architecture overview](architecture/OVERVIEW.md) |
| Maintain playback, queue or offline media | [Current application contracts](architecture/PLAYBACK.md) |
| Understand library and recommendations | [Goal 7](goals/07/README.md) · [Goal 8](goals/08/README.md) |
| Diagnose a provider or scraper regression | [Web contract tests](goals/09/web-contracts.md) |
| Prepare production release | [Goal 9 release gate](goals/09/README.md) |
| Check development progress or choose the next task | [Roadmap](ROADMAP.md) |

## Documentation by topic

| Area | Contents |
| --- | --- |
| [Architecture](architecture/README.md) | Core, playback, Android, iOS, desktop, engine trust and release contracts |
| [Goals](goals/README.md) | Implementation specifications and acceptance requirements |
| [Design](design/README.md) | Visual direction, brand assets and provenance |
| [Archive](archive/README.md) | Superseded engine proposals and historical runtime measurements |
| [Goal 4.4 evidence](goal4.4/README.md) | Identity/catalog investigations and regression evidence |

## Key current contracts

- [Android V8](architecture/ANDROID-V8-RUNTIME.md),
  [process/IPC](architecture/ANDROID-EXTRACTION-PROCESS.md),
  [ABI packaging](architecture/ANDROID-ABI-PACKAGING.md).
- [iOS WebKit/JSC runtime and TLS](architecture/IOS-JSC-RUNTIME.md).
- [Desktop extraction and build integration](architecture/MEDIA-EXTRACTION.md).
- [Engine updates](architecture/ENGINE-UPDATES.md),
  [release pipeline](architecture/ENGINE-RELEASE-PIPELINE.md),
  [modular packaging](architecture/MODULAR-ENGINE-PACKAGING.md).
- [Current playback and offline](architecture/PLAYBACK.md),
  [mobile background audio](architecture/MOBILE-BACKGROUND-AUDIO.md),
  [extraction errors](architecture/EXTRACTION-ERRORS.md).
- [Goal 6](goals/06/README.md), [Goal 7](goals/07/README.md),
  [Goal 8](goals/08/README.md), [Goal 9](goals/09/README.md),
  [visual direction](design/visual-direction.md).
- Historical [Goal 5 playback](architecture/PLAYBACK-V1.md) and
  [original Goals 7–9 outline](goals/07-09.md) are retained for context.

## Maintenance conventions

- Put practical cross-platform instructions in the build/update guide;
  keep platform-specific contracts and technical details in architecture.
- Keep numbered goal specifications and historical evidence intact.
- Archive superseded studies instead of treating their old measurements or
  QuickJS-specific instructions as current. Retain old-path notices when
  moving linked documents.
- Use relative links within the repository. Update navigation when adding
  or relocating documentation. Do not duplicate current version pins in
  multiple guides; the
  [runtime lock](../packages/tunehub_ytdlp/lib/runtime.lock.json) and scripts
  are authoritative.
- Distinguish actual verified results from planned checks or historical
  measurements. Do not imply production readiness from a successful build.
