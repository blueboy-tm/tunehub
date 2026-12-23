# TuneHub roadmap

Owner decision after Goal 5: production UX and intelligent playback precede
personal library and recommendations. This replaces the old ordering.
Historical baseline: master c3985a1 (PR #11). Goals 1–8 are now integrated.
Goal numbers are stable;
do not renumber completed work or reinterpret historical phase reports.

| Goal | Scope | Status |
| --- | --- | --- |
| 1–4 | Core, discovery/provider integration, identity/catalog/artwork and architecture | Merged |
| 5 | Extraction, managed runtimes, secure native audio/video, mobile background audio | Merged (development milestone) |
| 6 | [Production UI, UX & Intelligent Playback](goals/06/README.md) | Integrated 6.11 candidate. Dart 165 passed. Flutter 310 passed and 2 skipped. Native macOS fixture passed and unsigned iOS Debug built. Owner accepted Goal 6 on December 16, 2026; outstanding device/release evidence remains pending for Goal 9. |
| 7 | [Music Library](goals/07/README.md) | Integrated, including local audio, offline quality attachments, downloads and UI refinements. Full release-device verification remains Goal 9. |
| 8 | [Recommendation & Queue](goals/08/README.md) | Integrated and owner-accepted on macOS (2026-12-23); live provider diagnostics documented, cross-platform validation pending. |
| 9 | [Production Release](goals/07-09.md#goal-9--production-release) | Pending; [web contract checks](goals/09/web-contracts.md) ready. |

## Historical implementation workflow

1. Follow the supplied mood reference and [visual-direction specification](design/visual-direction.md), with [asset provenance](design/assets.md). Do not copy the reference layout or invent unsupported UI data. Review token/typography refinements during 6.2.
2. Start feature/production-ui from the accepted documentation/master baseline.
   First implement the English/Persian generated localization foundation (6.1A.1–2) before the new UI, and shared sorting (6.3A) before Search/Details. Owner decision: defer 6.1A.3 additional-language expansion to the Goal 9 pre-release gate; continue UI development with en/fa and generated messages only. Select one numbered task from Goal 6; each has dependencies, non-goals,
   acceptance checks and tests. Split further only when needed; keep IDs.
3. Inspect actual code and tests; report plan, then implement and validate the
   chosen task only. No broad migration or unrelated dependency upgrades.
4. Update task status/evidence in the Goal 6 index in the same PR. Report
   exact commit, tests/pass/skip/failure counts and native observations.
   Merge approved small PRs into the feature branch; master integration
   requires owner approval after the milestone gate.
5. Goal 6 is owner accepted. Follow the numbered [Goal 7 specifications](goals/07/README.md)
   for library development, one bounded task at a time. Goals 8–9 remain outlines;
   do not implement their features in Goal 7.

The implementation workflow above records the earlier milestone sequence. Goal 9 is the next gate.

Required throughout: root Dart/Flutter regressions for affected layers,
sanitized fixtures, no disabled-provider traffic, exact recording identity,
no unsafe runtime/relay changes, no false test claims. Preserve user data
and preferences. No production publishing or key changes without approval.

## Baseline verification and release debt

Owner ran full Flutter suite on 6b59a88: 238 passed, 2 skipped, 0 failed,
flutter analyze clean. Apple plugin/Podfile configuration commit 6f2ea80
followed; PR #11 Python regression succeeded. Actual devices previously
validated portions of Android arm64, iOS Release, macOS and Linux playback.
Do not claim every build or codec verified. Pending release validation:
clean Apple builds with new plugins, mobile system artwork and video-mode
background behavior, Windows playback/ABI support, Android x86_64 and
16 KiB device execution, signed production publication/lock sync, licenses,
distribution/signing and complete native UX regression. Goal 9 closes these
or records owner-approved support exclusions; goal completion is not release.
