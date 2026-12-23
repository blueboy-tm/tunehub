# Goal 9 — Production release

Status: **pending** (2026-12-23). Goals 1–8 are integrated; the owner accepted
the recommendation/home feature on macOS and exercised earlier iPhone
library/offline builds. This document organizes the release gate; it does not
claim release approval or that the following checks have already passed.
The 1.0.0 source milestone (app build 2) identifies the integrated application;
a Git tag is not a signed installer or production distribution approval.

See the [original Goal 9 scope](../07-09.md#goal-9--production-release),
[Build, update and release](../../BUILD-AND-UPDATE.md) and
[project README](../../../README.md).

## Evidence available before the release gate

| Area | Existing evidence | What remains |
| --- | --- | --- |
| Goal 8 regression | 193 core and 544 app tests passed; two app platform skips in the final feature run | Re-run full suites for the final release revision |
| Web diagnostics | 243 focused offline tests, 11 live discovery and 4 live extraction contracts passed | Repeat required public contracts at the release gate; upstream availability can vary |
| Recommendation live contracts | 9/12 passed; two TLS failures and one safe backoff stop (ListenBrainz) | Investigate external failures without weakening security; record scope |
| macOS | Owner tested Home, queue, artist artwork and View More | Final signed release candidate, performance and full native regression |
| iPhone | Earlier signed builds installed; owner exercised the library/offline features | Final release candidate including Goal 8, lifecycle, artwork and codecs |
| Android and Linux | Historical native tests/builds for portions of playback and extraction | Current release revision, supported ABIs/OS versions, background and video |
| Windows | Native source/build target exists | Native build, architecture and playback verification |

The 1.0.0 version metadata change was checked on 2026-12-23: core 196 passed / 23 opt-in live skips; app 545 passed / 6 skips (four opt-in live extraction, two platform); extraction package 13 passed; all three analyzers clean. This is deterministic regression evidence, not a native release build or production approval.

Other observations in the table are historical.
See [web contract diagnostics](web-contracts.md) and
[Goal 8 verification](../08/README.md#goal-8-final-verification-and-service-change-diagnostics-2026-12-23).

## Release checklist

- [ ] **9.1 Support matrix** — clean checkout, native builds and real smoke
  on each claimed OS/ABI; Android API 29+, arm64/x86_64 and 16 KiB,
  iOS/macOS/Xcode and Windows/Linux capability, actual codecs and signing.
  Record supported restrictions rather than imply unverified platforms work.
- [ ] **9.2 Reliability and performance** — cold/warm discovery and startup,
  source/quality transitions, long radio sessions, app lifecycle, battery,
  memory, network loss, offline transfer/recovery and storage reclamation.
- [ ] **9.3 Security and privacy** — provider permissions and identity,
  relay/redirect/SSRF/TLS/cookie handling, native IPC and authenticated
  runtime/engine lifecycle, absence of secrets, raw URLs and private
  history in logs or persistent caches.
- [ ] **9.4 Engine pipeline** — verify runtime pins, signed candidate
  compatibility, native checks, feeds, owner approval, trust configuration,
  rollback and bundled lock synchronization. Do not publish merely because
  a candidate workflow is green.
- [ ] **6.1A.3 Localization and accessibility** — finish owner-approved
  additional locales, ARB/ICU completeness and native declarations,
  RTL, large text, contrast, screen readers and responsive screen checks.
- [ ] **9.5 Distribution** — select project license, check third-party
  licenses/source and provider terms, privacy disclosures, branding/app ID,
  distribution signing/notarization and store requirements.
- [ ] **9.6 Release candidate** — complete all deterministic and required live
  checks on the final commit, execute native matrix and record known
  limitations, versions, release notes and recovery/rollback. Obtain owner
  go/no-go before any public distribution or protected signing/publication.

## Commands and reporting

From repository root (Flutter and native dependencies prepared as documented):

```sh
dart pub get
dart analyze lib bin example test
dart test
(cd app && flutter pub get && flutter gen-l10n && flutter analyze && flutter test)
python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
bash app/tool/check_web_contracts.sh
```

Optional, independent live diagnostics (not a substitute for physical-device
playback):

```sh
bash app/tool/check_web_contracts.sh --live-discovery
bash app/tool/check_web_contracts.sh --live-extraction
bash app/tool/check_web_contracts.sh --live-recommendations
```

Record for every release candidate: commit, toolchain, runtime lock, actual
device/OS/ABI, build channel/signing, exact commands, pass/fail/skip counts,
live network conditions and native outcomes. Do not count skips as passes.
Use public authorized fixtures and sanitize logs. Mark unresolved or
untested targets explicitly.
