# Media extraction — phase 2.1/2.2 (Linux runtime candidate)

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

On Linux, absence of runtime yields a typed error (e.g. `runtime_missing`,
`runtime_integrity_failed`); other OS targets yield `runtime_platform_not_supported`.
Windows/macOS runtime packaging and Android/iOS embedded engines remain future
work. No hot update, audio/video download, UI or player implemented here.

## Flutter usage (future consumer)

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
origins. Cookie files remain explicit, private and provider-scoped. Player
integration must honor cookie scope, redirects, HLS child requests and proxy
routing. Expiration is a hint, not proof of availability. Avoid DRM formats.

## Runtime updates, integrity and distribution

To upgrade, review upstream release notes, update versions/asset names/SHA-256
in `runtime.lock.json` from official release metadata, rebuild and rerun
extraction and integration tests. No updater runs on end-user devices yet.
Build hashes pin the downloaded bytes; the generated manifest records the
unpacked hashes for installed-file corruption checks, not a signature against
an attacker replacing the entire bundle. Release signing and any dynamic
update manifest/signature/rollback mechanism are future work.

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

## Verification

Authoring environment lacks Dart/Flutter and DNS access to GitHub downloads.
Five offline Python provisioner tests passed using synthetic files (cache reuse,
SHA-256 rejection, repairing corrupt staged files, ZIP traversal/member handling,
unsupported architecture). CMake fixture build and install smoke also passed
(using a dummy C target, not Flutter). Dart/Flutter analysis, all Dart tests, actual pinned
binary downloads, real extraction, Flutter Linux packaging and mobile testing
must run on the owner's host. No remote branch, push or deployment performed.
