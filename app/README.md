# TuneHub app

Native Flutter client backed by the local pure Dart core. See the
[roadmap](../docs/ROADMAP.md) and [architecture index](../docs/README.md).

## Local checks

From app/:
```sh
flutter pub get
flutter analyze
flutter test
```

Resolve the committed dependency constraints; review generated lockfile/plugin
changes. Do not commit generated runtime payloads, personal signing settings,
local user data or raw provider captures.

For the complete fresh-checkout, build and engine-update procedure, see the
[build, update and release guide](../docs/BUILD-AND-UPDATE.md).

## Native development

Desktop: install the host toolchain and follow
[desktop runtime preparation](../docs/architecture/MEDIA-EXTRACTION.md).
Linux video builds require libmpv and libepoxy development libraries.
`flutter run -d linux`, `flutter run -d macos` or `flutter run -d windows`
on their respective hosts. Runtime download and signing configuration are
described in [engine updates](../docs/architecture/ENGINE-UPDATES.md). Use the
[owner-provided desktop key](../docs/BUILD-AND-UPDATE.md#owner-provided-desktop-public-verification-key)
for normal desktop builds and the [standalone command](../docs/BUILD-AND-UPDATE.md#standalone-apk-with-signed-engine-updates)
for Android engine update builds.

Android (API 29+, arm64-v8a and x86_64 targets): from repository root,
```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter pub get
flutter run -d DEVICE
```
Rebuild the bridge after Python preparation. See [V8 runtime](../docs/architecture/ANDROID-V8-RUNTIME.md)
and [extraction process](../docs/architecture/ANDROID-EXTRACTION-PROCESS.md).

iOS (macOS/Xcode, signed physical-device build):
```sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_python.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ejs.sh
cd app
flutter pub get
flutter run --release -d DEVICE
```
Python preparation includes pinned certifi. See [iOS WebKit runtime](../docs/architecture/IOS-JSC-RUNTIME.md).
Device signing and CocoaPods/toolchain requirements apply to Apple builds.
Keep local signing credentials outside Git.

## Playback

Tap a playable track to start a session; Mini Player persists while browsing.
Now Playing offers seek, volume, source and eligible audio/video quality
switching, and explicit track details. Mobile background audio supports system
media controls and artwork. The local library, multi-quality offline
attachments, download manager and contextual queue/radio are integrated.
Individual discovery picks start radio; explicit collection queues remain
closed. The complete current feature set is in [the project README](../README.md).
See [playback](../docs/architecture/PLAYBACK-V1.md),
[background audio](../docs/architecture/MOBILE-BACKGROUND-AUDIO.md),
[Music Library](../docs/goals/07/README.md) and
[Recommendation & Queue](../docs/goals/08/README.md). Full device and
video-mode background continuity verification remains a release gate.

Linux native quality smoke:
```sh
flutter test -d linux integration_test/playback_quality_native_smoke_test.dart
```
The test generates local fixtures with FFmpeg/libx264; those developer tools
are not runtime dependencies. Optional
`--dart-define=PLAYBACK_YTDLP_RUNTIME=/absolute/path/to/runtime` enables the
live public YouTube check. Physical device/native validation is separate from
offline Flutter tests. Report actual platform, configuration, and results.

## Localization development

From app/, run `flutter pub get` and `flutter gen-l10n` before `flutter analyze`
and `flutter test`. The UTF-8 ARB files in lib/l10n are authoritative;
generated sources in lib/l10n/generated are ignored. See
[Goal 6.1A](../docs/goals/06/6.1A-localization.md). Only English and Persian
are exposed until additional translations are complete and reviewed.
Use generated `AppLocalizations` getters and methods for labels and entire
parameterized messages, never raw exceptions or inline bilingual strings.
For a new locale, copy the English message schema, translate every message
without changing ICU placeholders, and run `flutter gen-l10n` and the
localization foundation tests. Add native locale declarations and complete
script/accessibility review before exposing it (6.1A.3).

## Design system development (6.2)

Owner deferred additional language files to the Goal 9 release gate; use
English and Persian generated resources for every new UI string until then.
The adaptive shell includes Home, Search, Library, History and Settings.
The pinned flutter_svg renderer needs `flutter pub get` and the resolved
`pubspec.lock` reviewed/committed before merging. Run
`flutter test test/design_system_shell_test.dart test/widget_test.dart test/playback_test.dart`
then the full suite. Visual review on narrow/wide physical targets and
light/dark/RTL is required; static contrast is not native evidence.

Visual refinement uses pinned `phosphor_icons: 3.0.1` (MIT). Resolve and
review the lockfile on the host; use `AppIcons` for explicit app icons.

The older `phosphor_flutter` 2.1.0 cannot compile on Flutter 3.44+
because `IconData` is final. The pinned `phosphor_icons` 3.0.1 fork uses
plain constant IconData and retains the Regular/Fill API. See
https://docs.flutter.dev/release/breaking-changes/icondata-class-marked-final
and https://pub.dev/packages/phosphor_icons/versions/3.0.1.
