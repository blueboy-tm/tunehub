# Media extraction — desktop preparation and runtime reference

> The platform-specific preparation commands and historical measurements below
> originated in phase 2.3–2.4. They are not the current milestone status.
> Goal 5 includes the player and signed updater: [playback](PLAYBACK-V1.md),
> [engine updates](ENGINE-UPDATES.md). Use the committed runtime lock and
> scripts for exact pins; Windows native verification remains open. Mobile
> uses [Android V8](ANDROID-V8-RUNTIME.md) and [iOS WebKit](IOS-JSC-RUNTIME.md).

Phase 2 is incremental on the phase 1 patch (all six phase 1 tests passed on
owner's host; live SoundCloud and YouTube Music extraction succeeded using
system tools). Existing discovery, identity, storage and UI remain unchanged.
The new `packages/tunehub_ytdlp` is a private pure Dart runtime package. It does
not replace the feature's `ExtractionBackend` interface or implement playback.

## Linux: build-time preparation, installed-app execution

The lock pins official release assets and SHA-256 digests from GitHub release
metadata: yt-dlp 2026.12.06 (standalone executable including Python and EJS),
Deno 2.9.9. Linux x64 and arm64 are configured. No unpinned latest release,
user-installed yt-dlp, Python, Deno, Node, FFmpeg or FFprobe is used by the app.
The normal Linux system libraries (glibc, GTK, etc.) are still required. Exact
minimum distro/CPU compatibility must be verified on target hosts; the Deno
binary may have stricter requirements than yt-dlp.

Build host prerequisites: Flutter Linux toolchain, Python 3.8+ (stdlib only),
and network access to GitHub release assets for the initial build. Python is
only a build tool. CMake automatically prepares verified runtime files under
`app/build/tunehub-runtime/<target>/` and installs them as executable programs
under `<bundle>/runtime/` beside the TuneHub executable. Install/distribute the
whole Flutter bundle, not the executable alone. Missing dependencies fail the
build. Subsequent builds reuse SHA-256-verified downloads until `flutter clean`
or manual deletion removes the build directory. The app never downloads tools
at startup. No system PATH fallback exists.

From repository root, for x64 Linux (substitute `linux-arm64` on arm64):

```sh
python3 packages/tunehub_ytdlp/scripts/prepare_runtime.py \
  --target linux-x64 --output app/build/tunehub-runtime/linux-x64
cd app
flutter pub get
dart format lib/features/media_extraction tool/extract_media.dart test/media_extraction_test.dart test/bundled_runtime_test.dart ../packages/tunehub_ytdlp/lib
flutter analyze --no-pub
flutter test --no-pub test/media_extraction_test.dart test/bundled_runtime_test.dart
# The CLI explicitly uses the prepared build runtime; no PATH lookup.
dart run tool/extract_media.dart --runtime-dir build/tunehub-runtime/linux-x64 SC 'https://soundcloud.com/reza-pishro-rail/mirrors'
dart run tool/extract_media.dart --runtime-dir build/tunehub-runtime/linux-x64 YM 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ'
flutter build linux --release
ls -l build/linux/x64/release/bundle/runtime/
```

The manual prepare command is only needed for CLI development without a
Flutter Linux build; `flutter build linux` runs it automatically. For arm64 the
bundle path is `build/linux/arm64/release/bundle`. CLI output is sanitized and
includes runtime versions and `source: bundled`. The full media result remains
available in memory via `media.raw` and `media.formats`. The CLI intentionally
omits signed URLs, headers and cookies. To test the *installed copy* rather
than the staging directory, use the release `bundle/runtime` path in the CLI.
For a stronger independent-tool test, compile the CLI and run with empty PATH:

```sh
# from app/ after a successful release build, x64 example
dart compile exe tool/extract_media.dart -o build/extract_media_smoke
env PATH= ./build/extract_media_smoke --runtime-dir build/linux/x64/release/bundle/runtime SC 'https://soundcloud.com/reza-pishro-rail/mirrors'
env PATH= ./build/extract_media_smoke --runtime-dir build/linux/x64/release/bundle/runtime YM 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ'
```

The compiled CLI is a development test, not an app feature. The Linux Flutter
app provider resolves runtime relative to `Platform.resolvedExecutable`, not
working directory. Both binaries and the manifest are checked on first use
and cached for the backend instance (restart after repairing installed files).
The process inherits only an allowlist of locale, home, temporary-directory
and proxy variables and receives a PATH pointing only to its runtime folder.
It disables external plugins, configs, self-update, remote EJS components and
other JS runtimes. This is not a general OS sandbox. Local cookie file paths
are made absolute before launching the child. No user-provided executable path
or environment override is accepted by the production provider.

On Linux, Windows and macOS, absence of runtime yields a typed error (e.g.
`runtime_missing`, `runtime_integrity_failed`); other OS targets yield
`runtime_platform_not_supported`. Android/iOS embedded engines remain future work. No hot update, audio/video download, UI or player implemented here.

## Windows: phase 2.3.1 one-folder runtime candidate

Windows x64 and arm64 select the official yt-dlp and Deno executables pinned
in the same lock (versions unchanged). The Visual Studio target architecture,
not the build host, determines which files CMake prepares. Both are installed
under `runtime/yt-dlp/` (the intact official Windows ZIP tree), alongside
`runtime/deno.exe` and `runtime/manifest.json` beside the Flutter runner. The
unique `yt-dlp.exe` within the archive is discovered at build time; no guessed
internal layout. Windows uses manifest schema 2, recording the executable
relative path and SHA-256 of every unpacked file, including DLLs. The loader
rejects missing, changed or unlisted files before launching. Linux remains on
schema 1 and its original standalone executable. Build/install replaces the
managed Windows runtime tree and removes the obsolete one-file executable. Python 3.8+ is a build-time dependency only; the provisioner
uses a Windows byte-range lock instead of Unix flock. Normal Windows OS and
Flutter/native plugin prerequisites (including any required VC++ redistributable)
still apply. Ship the whole release directory, not just tunehub.exe.

The pinned Windows assets are `yt-dlp_win.zip` (x64) and
`yt-dlp_win_arm64.zip` (arm64). Their archive SHA-256 values come from the
same official release metadata. Extraction rejects unsafe paths, duplicate
or case-colliding entries, symlinks, special files, excessive entry counts
and oversized expanded archives. No network fetch or unpack at app startup.
The owner's preliminary x64 benchmark (3 runs each, independent processes)
showed startup median 2.959 s -> 0.356 s; SoundCloud 4.481 s -> 1.755 s
(one one-folder outlier of 9.129 s); YouTube Music 6.222 s -> 4.139 s.
Raw format signatures matched (2 SC, 44 YM, including non-playable formats).
Owner reported 39.48 MiB expanded executable directory; the installed total
may vary with archive layout. This is not yet a benchmark of this integration.

PowerShell, from repository root (x64 example):

```powershell
python -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
python packages/tunehub_ytdlp/scripts/prepare_runtime.py --target windows-x64 --output app/build/tunehub-runtime/windows-x64
cd app
flutter pub get
flutter analyze --no-pub
flutter test --no-pub test/media_extraction_test.dart test/bundled_runtime_test.dart
flutter build windows --release
Get-ChildItem .\build\windows\x64\runner\Release\runtime
```

The prepare command is optional for a Flutter build; CMake invokes it itself.
The Linux-only QuickJS benchmark is not shipped and its two POSIX fixture tests
are skipped on Windows. The runtime manager uses absolute executable paths and
preserves essential Windows OS, user profile, temp and proxy variables while
excluding arbitrary inherited environment and using its private PATH. It does
not inherit Python/Deno configuration variables. UTF-8 is explicitly requested
from yt-dlp. The Windows path and arguments are passed without invoking a shell.
Paths containing spaces are covered by argument fixtures. Non-ASCII environment
values are subject to Dart Process.start's documented portability limitations;
real non-ASCII installation/user paths require native smoke testing.

From app/ after build, compile the development CLI and run against the installed
copy with the parent PATH removed:

```powershell
dart compile exe tool/extract_media.dart -o build/extract_media_smoke.exe
$runtime = (Resolve-Path .\build\windows\x64\runner\Release\runtime).Path
$smoke = (Resolve-Path .\build\extract_media_smoke.exe).Path
$oldPath = $env:Path
try {
    $env:Path = ''
    & $smoke --runtime-dir $runtime SC 'https://soundcloud.com/reza-pishro-rail/mirrors'
    & $smoke --runtime-dir $runtime YM 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ'
} finally { $env:Path = $oldPath }
```

A missing-FFmpeg warning may still occur during format selection; FFmpeg is not
required for this extraction-only flow. Do not hide unrelated warnings. Empty
PATH is not a fully clean VM, nor does it prove all Windows DLL dependencies are
bundled. Native process startup, Deno/EJS, TLS, Unicode paths, debug/release,
ARM64 and clean-machine redistribution remain verification gates. The current
candidate was prepared using Linux-hosted synthetic fixtures, not Windows/VS.
The prior one-file x64 integration passed native tests on the owner host;
the new one-folder integration and ARM64 still require native verification.
No player, updater, Spotify changes or platform-wide networking changes.

## macOS: phase 2.4 one-folder runtime candidate

The official Universal `yt-dlp_macos.zip` includes CPython, EJS and native
libraries. The Xcode Runner build phase selects `macos-arm64`, `macos-x64`, or
`macos-universal` from `ARCHS`. A universal build uses one intact yt-dlp tree
and two native Deno executables, not two copies of Python. The Dart loader
selects Deno using the current process ABI, verifies all bundled files, and
requires executable permissions on the actual tool entrypoints. The build
rejects ZIP links, traversal, unsafe or ambiguous paths, oversized archives,
and unexpected layout. The conservative archive parser also rejects non-ASCII
member names; the pinned archive must pass this validation on the owner host.

Local build candidate: the mixed PyInstaller tree is preserved under
`Contents/Resources/tunehub-runtime`, with the original upstream signed bytes.
The build verifies the upstream yt-dlp and Deno signatures and copies before
Xcode signs the containing app. No `--deep` signing, lipo, App Sandbox or
Gatekeeper changes, or runtime modification after signing. This is **not** a
validated Developer ID / notarization or Mac App Store layout. A separate
release-signing pass must review nested code locations, sign all necessary
components inside-out, preserve required helper entitlements, regenerate the
manifest after any byte-changing signature operation, and sign the app last.
Do not distribute this candidate until the release gates are resolved. Direct
child processes are expected to inherit the parent's sandbox restrictions;
actual in-app extraction is a required native smoke test.

Intel: build configuration supported; native execution intentionally untested.
Apple Silicon: owner verified raw one-folder startup median 0.251 s vs 7.644 s
one-file (first one-folder run 7.907 s), SC 3.157 s / 2 formats and YM 4.087 s /
44 raw formats, 5/5 stable for each provider with an empty parent PATH. These
are raw runtime tests, not proof of installed bundle or sandbox behavior.
The owner also verified the raw upstream tool signatures. Xcode integration,
Dart tests, and the in-app smoke entrypoint still need native verification.

From repository root (Python 3.8+; no runtime dependency on host Python):

```sh
python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
cd app
flutter analyze --no-pub
flutter test --no-pub test/media_extraction_test.dart test/bundled_runtime_test.dart
flutter build macos --release
APP="$PWD/build/macos/Build/Products/Release/TuneHub.app"
codesign --verify --deep --strict --verbose=2 "$APP"
ls -lah "$APP/Contents/Resources/tunehub-runtime"
dart compile exe tool/extract_media.dart -o build/extract_media_smoke
env PATH= ./build/extract_media_smoke --runtime-dir "$APP/Contents/Resources/tunehub-runtime" SC 'https://soundcloud.com/reza-pishro-rail/mirrors'
env PATH= ./build/extract_media_smoke --runtime-dir "$APP/Contents/Resources/tunehub-runtime" YM 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ'
```

The CLI tests the installed files but is not sandboxed. Use the separate
explicit Flutter entrypoint for a release-mode in-app smoke, with the existing
Runner sandbox entitlements and default runtime resolution. It prints only
provider, duration, count, versions and sanitized warnings, then exits. Close
the normal app first. This temporarily replaces the local release app; rebuild
with the ordinary entrypoint immediately afterward, even if the test fails.

```sh
flutter build macos --release --target=tool/macos_runtime_smoke.dart
codesign --verify --deep --strict --verbose=2 "$APP"
env PATH= "$APP/Contents/MacOS/TuneHub"
flutter build macos --release --target=lib/main.dart
```

The phase adds only build-time provisioning and extraction integration; no
player, updater, provider changes, remote components, FFmpeg or FFprobe.

## Flutter extraction API (used by the current player)

```dart
final extractor = ref.read(mediaExtractorProvider);
final media = await extractor.extractItem(item, 'SC');
final raw = media.raw; // full yt-dlp JSON, memory only
final formats = media.formats; // typed HTTP(S) media formats
```

Explicit source only; use authorized media. Spotify stays metadata-only. No
access-control bypass, DRM handling, proxy, download, credential acquisition or
automatic source substitution. Initial host allowlist is not a general network
sandbox. Provider changes discard stale results; cancellation of a running
process on policy change remains future work. Reuse the Riverpod service;
standalone callers must avoid concurrent writes to the same cookie file.

## Session boundary

Never persist or log `raw`, signed URLs or credentials. Derived HTTP headers
are allowlisted and format-specific; do not forward them across unrelated
origins. Cookie files remain explicit, private and provider-scoped. Player integration uses the [secure relay](PLAYBACK-V1.md) and must preserve cookie scope, redirects and HLS child request checks. Expiration is a hint, not proof of availability. Avoid DRM formats.

## Runtime updates, integrity and distribution

To refresh the build-time bundle, use the reviewed signed-checksum pin updater
or approved publication workflow described in [Engine updates](ENGINE-UPDATES.md).
The committed `packages/tunehub_ytdlp/lib/runtime.lock.json` is authoritative;
do not manually replace digests without upstream verification. Rebuild and rerun extraction
and integration tests. Build hashes pin the downloaded bytes. Generated
manifests record each installed file's digest. See [Engine updates](ENGINE-UPDATES.md)
for runtime inventory, release checks, desktop rollback and signed mobile updates.

Sources:
- https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.06
- https://github.com/denoland/deno/releases/tag/v2.9.9
- https://github.com/yt-dlp/yt-dlp/wiki/EJS
- https://api.github.com/repos/yt-dlp/yt-dlp/releases/tags/2026.12.06
- https://api.github.com/repos/denoland/deno/releases/tags/v2.9.9

Release gate: review provider terms, the yt-dlp standalone executable's GPLv3+
license implications (including bundled dependencies), Deno MIT and third-party
notices, redistribution requirements and source/notice obligations before
publicly distributing the binary bundle. This candidate does not select a
TuneHub license or complete a distribution compliance review.

## Verification — historical Linux authoring checks

The phase 2.2 authoring environment lacks Dart/Flutter and DNS access to GitHub downloads.
Five offline Python provisioner tests passed using synthetic files (cache reuse,
SHA-256 rejection, repairing corrupt staged files, ZIP traversal/member handling,
unsupported architecture). CMake fixture build and install smoke also passed
(using a dummy C target, not Flutter). Dart/Flutter analysis, all Dart tests, actual pinned
binary downloads, real extraction, Flutter Linux packaging and mobile testing
must run on the owner's host. No remote branch, push or deployment performed.

### Phase 2.3 authoring checks

All 15 offline Python tests passed on Linux after applying the patch to a
reconstructed baseline with matching upstream Git blob hashes. The Windows
CMake include passed synthetic build/install fixtures for both target selections
and rejected Win32; these are not actual Windows, Visual Studio or Flutter
builds. Windows-specific locking and Dart subprocess behavior, real binaries,
Flutter analysis/tests and end-to-end extraction remain to be tested on Windows.
No branch push or deployment performed.
