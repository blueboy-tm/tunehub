# iOS simulator AudioUnit candidate

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/MOBILE-BACKGROUND-AUDIO.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/IOS-AUDIO-OUTPUT.md).


The pinned media_kit_libs_ios_video 1.1.4 uses Darwin build v0.6.0
(sha 4286f5557bdccc0747030e3c376ce5cd160a96a0). Its mpv build script
starts with audiounit disabled and enables it only for OS=ios, not
OS=iossimulator. This explains the missing driver in the prior simulator
validation. It is separate from Python/EJS/WebKit. The prior null-output
probe established decoding, not sound. Real iPhone audio is still unverified.

The local candidate enables IOS_OPTIONS for iossimulator without enabling
the unsupported simulator ios-gl interop. It builds only ARM64 simulator
video/default from the exact original upstream source and downloads lock.
It checks the published plugin and original framework archive SHA-256, keeps
all original frameworks and device binaries, and replaces only the simulator
ARM64 Mpv slice. It checks exported mpv symbols, simulator platform, the
AudioUnit driver marker, dependency names and the unchanged Intel slice.
No shared pub-cache changes, new FFmpeg executable, backend replacement or
production download mechanism. The candidate is not a published binary and
its compatibility has not yet been validated with current Xcode.

## Validate on Apple Silicon macOS

Use an isolated worktree and the existing prepared iOS Python assets. First run
the local audio smoke against the existing package to capture baseline:

```sh
cd app
flutter run --debug -d SIMULATOR --target=tool/ios_audio_smoke.dart
```

Tap Run; the smoke uses two locally generated quiet PCM tones (44.1 and 48 kHz),
requires actual current-ao=audiounit and valid audio-out-params, checks position
and errors, and asks the tester to confirm audible output. It cannot certify
audibility by itself. Do not use a null-output override.

To prepare the corrected local package, install the required upstream build
tools if not already present (cmake, go, meson, ninja, nasm, Xcode; Python 3.12+
for safe archive extraction). The old upstream recipe expects Xcode at
/Applications/Xcode.app. From the repository root:

```sh
python3 app/tool/prepare_ios_simulator_audio.py \
  --work-dir /tmp/tunehub-ios-audio-candidate --activate
cd app
flutter pub get
flutter run --debug -d SIMULATOR --target=tool/ios_audio_smoke.dart
```

Use a new workspace without spaces; existing overrides are never replaced.
The local override changes dependency resolution; do not commit its generated
lockfile, override, binaries or evidence. Reuse the generated package for
subsequent tests. If Xcode or a pinned upstream tool fails, report the exact
failure and fix only the directly related build issue; do not skip integrity
or audio checks. If the AudioUnit driver exists but device initialization
still fails, inspect native OSStatus, output format and channel layout before
changing audio session management. The old driver may need a further
simulator-specific compatibility patch. After local tones pass, run normal
YouTube Music, YouTube and SoundCloud playback, pause/resume, seek and a video
smoke, without bypassing the normal relay. Verify physical iPhone separately.
Remove the local override and regenerate the original hosted-package lock
after the experiment. Only a tested, checksummed and license-reviewed
artifact/integration should become a permanent dependency.

References:
- https://github.com/media-kit/libmpv-darwin-build/blob/4286f5557bdccc0747030e3c376ce5cd160a96a0/scripts/mpv/build.sh
- https://github.com/media-kit/media-kit/issues/632
