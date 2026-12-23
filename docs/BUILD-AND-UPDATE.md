# Build, update and release guide

This is the practical runbook for a fresh checkout, daily development, native
application builds and approved engine updates. The current scripts and
[architecture contracts](README.md) are authoritative. Commands assume Bash
on Linux for Android, or the native host for desktop/iOS. Run commands from
the repository root unless a step explicitly changes directories.
Current production acceptance criteria are in the [Goal 9 release checklist](goals/09/README.md);
[web contract checks](goals/09/web-contracts.md) cover fragile public interfaces.

## 1. Understand the three separate update paths

| Operation | What it changes | What it does not change |
| --- | --- | --- |
| Git clone / pull | Source, build scripts, committed dependency and runtime pins | Generated native runtime, installed APK or installed engine |
| Local app build | App code and the bundled runtime from the checked-out pins | GitHub engine feeds |
| Approved engine publication | Signed Android standalone and desktop feeds; then bundled pins through a lock-only PR | An existing APK's bundled files or native Python/V8 libraries |

The shared [runtime lock](../packages/tunehub_ytdlp/lib/runtime.lock.json) is the
source of truth for bundled yt-dlp, Deno, EJS, CPython and compatibility pins.
Do not infer the bundled version from upstream's latest release. A signed
installed engine can be newer than the bundled fallback.

Android's `app/android/.generated/` directory is ignored by Git on purpose:
it contains pinned downloads, prepared CPython libraries, headers, runtime ZIPs
and the compiled JNI bridge. A fresh clone is not a prepared build environment.
Do not commit these generated files, signing credentials, local data or logs.

## 2. Fresh checkout or update an existing checkout

For a fresh checkout:

```sh
git clone https://github.com/blueboy-tm/tunehub.git
cd tunehub
git switch master
```

For an existing checkout, first review local changes (`git status`); do not
discard them to make a pull succeed. Then:

```sh
git switch master
git pull --ff-only origin master
git rev-parse HEAD
```

Install Flutter/Dart meeting the SDK constraints in the committed pubspecs,
Git, Python 3, and the native platform toolchain. Python 3.11+ is recommended
for the release and ABI verification tooling. Ensure access to official
upstream downloads and enough disk space. Check the installed tools:

```sh
flutter doctor -v
python3 --version
```

Resolve dependencies and regenerate localization:

```sh
dart pub get
(cd app && flutter pub get && flutter gen-l10n)
```

Use the committed lockfiles; review unexpected changes rather than running
unrelated dependency upgrades. Newer-version notices from pub are not by
themselves build failures.

## 3. Android: prepare Python and build the native bridge

The current Android runtime uses embedded CPython and Javet/V8, not QuickJS.
Android API 29+ and arm64-v8a / x86_64 are supported by the build tooling.
Use a Linux build host for the existing bridge script (it selects the
`linux-x86_64` NDK toolchain). Configure the Android SDK and install the NDK
used by the script (default `28.2.13676358`); consult Flutter/Gradle for the
SDK/NDK requirements as well. The bridge script uses `ANDROID_NDK_HOME` if set,
otherwise the SDK's pinned NDK. It finds the SDK using `ANDROID_SDK_ROOT`,
`ANDROID_HOME`, or the default under `$HOME/Android/Sdk`.
The preparation script also uses curl, tar and sha256sum.

From the repository root, run **both scripts in order** after a fresh clone
and after a runtime-affecting update:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
```

Preparation downloads/reuses checksum-verified pinned CPython, yt-dlp and EJS,
adds the project's embedded extraction code and writes ABI-specific runtime
ZIPs. It replaces the previous generated Python tree, including any previously
compiled bridge. The second script compiles and verifies the JNI shared
library and writes the bridge protocol marker. Both scripts prepare both ABIs
even if the final APK targets only one.

Re-run this pair after changes to the runtime lock, Android Python source,
bridge C source, preparation tooling or runtime protocol. If unsure after a
pull, run both; the download cache avoids downloading unchanged assets.
Ordinary Dart/UI-only changes do not inherently require regenerating a valid
native runtime. Gradle does not currently run these preparation scripts for you.

### Diagnose missing or stale runtime

Gradle's `verifyTuneHubPython` expects both markers for each target ABI to read
`embedded-v8-v1` (see the current
[Gradle configuration](../app/android/app/build.gradle.kts)):

```sh
p=app/android/.generated/python/arm64-v8a
cat "$p/bridge-protocol.txt" "$p/bridge/bridge-protocol.txt"
ls -l "$p/bridge/libtunehub_python.so" \
  "$p/assets/python/arm64-v8a/runtime.zip" \
  "$p/assets/python/arm64-v8a/runtime.sha256"
```

A missing marker and a wrong marker produce the same error:
`Stale Android runtime for arm64-v8a; regenerate Python and rebuild the V8 bridge.`
On a fresh clone this usually means the files have not been generated at all.
Do not edit marker files to bypass validation: regenerate real runtime files.
The markers check the protocol, not every runtime-lock change, so successful
validation alone is not proof the bundle contains the latest committed yt-dlp.
`flutter clean` is not a replacement for either preparation script.

## 4. Android APK builds

From the repository root after preparation:

```sh
cd app
flutter pub get
flutter gen-l10n
flutter build apk --release --target-platform android-arm64
```

The default engine channel is `store`. Store builds update their bundled
engine through a signed application update; they do not install downloadable
standalone engines. The default output for the command above is
`app/build/app/outputs/flutter-apk/app-release.apk` (relative to repository root).

### Standalone APK with signed engine updates

Use the trusted production Android Ed25519 public key configured by the
release owner (`TUNEHUB_ANDROID_PUBLIC_KEY` in GitHub repository variables).
It is Base64 DER SPKI, not the desktop raw key or a private key. The owner
provided the following current public verification key on 2026-12-23.
Run from `app/` after preparing the runtime:

```sh
env TUNEHUB_ENGINE_CHANNEL=standalone \
  TUNEHUB_ENGINE_PUBLIC_KEYS='MCowBQYDK2VwAyEAlLoe4tOZBINA69FtKMqHUbmwYwBDk+CCCUNyCgoFOoQ=' \
  flutter build apk --release --target-platform android-arm64
```

For an x86_64 emulator/target use `--target-platform android-x64`.
Do not build unsupported arm32/x86 targets. To build and inspect separate APKs
for both supported ABIs, run from the repository root:

```sh
bash packages/tunehub_ytdlp/scripts/build_android_split_apks.sh
```

For standalone split APKs, pass the same environment variables to that
script. Its checked artifacts are in `app/build/tunehub-abi-apks/`.
See [ABI packaging](architecture/ANDROID-ABI-PACKAGING.md) for the separate
zipalign and native checks.

The engine signature is distinct from APK signing. The current release
Gradle configuration uses the debug signing config for development; configure
real distribution signing, protect the keystore and review distribution
requirements before a production release. An APK called "release" is not
automatically production-signed. Test installation and extraction on a
real supported device; a successful compile is not a native smoke test.

## 5. Other native platforms

### iOS (macOS/Xcode)

From repository root:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_python.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ejs.sh
cd app
flutter pub get
flutter gen-l10n
flutter build ios --release
```

Configure Apple signing/provisioning and native plugin tooling first. Re-run
the appropriate preparation scripts after pin/runtime changes (all three for
a fresh checkout). Python preparation includes pinned certifi. iOS uses the
OS WebKit/JavaScriptCore runtime and signed app updates, not standalone
downloadable Android engines. Verify on a signed physical device.
See [iOS runtime](architecture/IOS-JSC-RUNTIME.md).

### Desktop (build on the corresponding native host)

From `app/`, resolve dependencies and choose the target command for your host:

```sh
flutter pub get
flutter gen-l10n
# Linux (install libmpv and libepoxy development packages)
flutter build linux --release
# macOS (Xcode and Apple tooling)
flutter build macos --release
# Windows (Visual Studio C++/Flutter tooling)
flutter build windows --release
```

These are alternatives, not a cross-compilation sequence. The desktop build
integration prepares the pinned runtime; for manual CLI preparation or
target-specific details see [desktop extraction/build](architecture/MEDIA-EXTRACTION.md).
The sandboxed macOS app gets new engine versions in signed app builds.
Linux and Windows in-app engine updates require the trusted raw Ed25519 public key via the
`TUNEHUB_DESKTOP_ENGINE_KEYS` Dart build definition (see
[desktop trust](architecture/DESKTOP-SIGNED-RUNTIME.md)). Desktop and Android
keys are separate trust domains. Distribution signing/notarization and native
tests remain platform-specific requirements.

#### Owner-provided desktop public verification key

For consistent updater trust, pin the owner's current desktop public key in
development runs and release builds. Run from `app/`:

```sh
flutter run -d macos \
  --dart-define=TUNEHUB_DESKTOP_ENGINE_KEYS=jxTwVU9b093SRw3kDB+9g+sMZmgrv1aKCrqjTYpFwbE=

flutter build macos --release \
  --dart-define=TUNEHUB_DESKTOP_ENGINE_KEYS=jxTwVU9b093SRw3kDB+9g+sMZmgrv1aKCrqjTYpFwbE=
```

Use the same desktop key definition for the appropriate Linux or Windows
build when targeting the corresponding signed desktop engine feed. macOS
still receives runtime changes through signed application builds, not
downloadable executable engine updates.

Both documented keys are **public Ed25519 verification keys**, not signing
secrets. The Android key is DER SPKI and the desktop key is raw 32-byte
Base64; they cannot be interchanged. Verify that these match the active
production repository variables before a production release. If the release
owner rotates either key, update this runbook and the explicit build trust
configuration together, using the [engine trust policy](architecture/ENGINE-UPDATES.md).
Do not put signing private keys in source, docs, build arguments or logs.

## 6. Update yt-dlp via GitHub Actions (recommended publication path)

There are two workflows, not one:

- [Engine candidates](https://github.com/blueboy-tm/tunehub/actions/workflows/engine-candidates.yml)
  generates an **unsigned** candidate. The schedule is `37 3 * * *` (03:37 UTC
  daily); actual scheduling can be delayed. Relevant pushes also trigger it;
  pull requests run regression checks without generating a candidate.
- [Publish approved engine](https://github.com/blueboy-tm/tunehub/actions/workflows/engine-publish.yml)
  is manually triggered and performs protected signing, publication and
  bundled-pin synchronization. The cron does not automatically sign or publish.

### A. Build a candidate for the latest master commit

1. Confirm the current `master` HEAD and the
   [latest stable upstream yt-dlp release](https://github.com/yt-dlp/yt-dlp/releases/latest).
2. Open **Engine candidates → Run workflow**, choose `master`. Leave
   `version` empty for normal latest-stable detection, or enter the exact
   latest stable tag to request rebuilding a candidate when feeds already
   advertise that version.
3. Wait for regression and candidate jobs to complete. A green run is not
   sufficient: check that the `engine-candidate` artifact exists and the
   Summary contains **Unsigned candidate**. The builder intentionally skips
   versions not newer than the bundled pin, even with an explicit version;
   it can also skip already advertised versions when the input is empty.
   An explicit version must match the upstream latest stable tag.
4. Check the run's branch and commit against the current default branch.
   Download/review the exact unsigned artifact and perform the required
   native compatibility and license/redistribution checks before approving.

The candidate builder verifies upstream signed checksums and produces a
reviewed scratch lock; it does not modify master, sign or publish an engine.
Artifacts currently expire after seven days.

### B. Obtain the exact two publish inputs

In the successful candidate run, copy:

- `candidate_run`: numeric ID in the URL
  `https://github.com/blueboy-tm/tunehub/actions/runs/<RUN_ID>`.
- `candidate_digest`: the 64-character lowercase SHA-256 of the unsigned
  **index.json**, under **Unsigned candidate** in the run Summary.

Do not use the Git commit SHA, workflow run number, artifact ID or the
SHA-256 of the artifact ZIP. If the summary is unavailable, download the
exact artifact, extract it into a fresh folder and hash its `index.json`
with `sha256sum index.json` (macOS: `shasum -a 256 index.json`).

### C. Sign and publish the approved candidate

Follow the [release pipeline](architecture/ENGINE-RELEASE-PIPELINE.md)
for trust provisioning and release gates. The owner must configure:

- Repository variables: `ENGINE_PUBLICATION_ENABLED=true` (only when
  approved), `TUNEHUB_ANDROID_PUBLIC_KEY`, `TUNEHUB_DESKTOP_PUBLIC_KEY`.
- Protected `engine-signing` environment with matching separate private PEM
  keys in secrets `TUNEHUB_ANDROID_PRIVATE_KEY` and
  `TUNEHUB_DESKTOP_PRIVATE_KEY`; restrict access to the default branch.
- Protected `engine-publishing` environment without private keys.

Never put private keys in Git, chat, build commands or artifacts.

Open **Publish approved engine → Run workflow**, choose `master`, enter
the exact candidate Run ID and digest and check
`native_and_license_reviewed` only after completing the required review.
Do not advance master between candidate generation and publication: the
signing workflow explicitly requires the same commit, branch, repository,
workflow path and successful candidate conclusion. If master changed,
generate and review a new candidate rather than weakening the check.

Monitor all three jobs:

1. `sign`: checks provenance and the unsigned index hash, signs with separate
   keys and uploads the signed artifact.
2. `publish`: verifies the signed artifact and updates the Android standalone
   and desktop release feeds. Signed sequences must increase; rebuilding the
   same version does not authorize overwriting an equal or newer sequence.
3. `sync-bundled-pins`: verifies the published lock, runs offline regressions
   and attempts a normal lock-only PR merge to master.

A failed pin-sync job does not undo an already successful publication.
Inspect the actual release state and PR, reconcile changes and respect branch
protection. Do not repeat publication blindly or bypass signed sequence checks.
After the lock-only PR merges, pull master and regenerate local runtimes
before producing a new APK/app containing the updated bundled engine.

### Manual bundled pin maintenance (not publication)

For an explicitly reviewed bundle-only update, use the existing verified
pin updater instead of hand-editing checksums:

```sh
# Substitute the exact reviewed stable tag for VERSION.
python3 packages/tunehub_ytdlp/scripts/update_runtime_pins.py --yt-dlp VERSION --dry-run
python3 packages/tunehub_ytdlp/scripts/update_runtime_pins.py --yt-dlp VERSION
git diff -- packages/tunehub_ytdlp/lib/runtime.lock.json
```

Requires GnuPG and the upstream signed checksums; follow
[engine updates](architecture/ENGINE-UPDATES.md). This is a separate
bundle-only maintenance path, not a prerequisite for publishing. Updating
the bundled pin first can make the candidate builder skip that version.
Review compatibility, run tests and use the normal reviewed PR process.
This does not update existing installed engines or publish signed feeds.

## 7. Troubleshooting

| Symptom | What to check / do |
| --- | --- |
| Stale Android runtime | Run both Android preparation scripts in order; check protocol markers, SDK/NDK paths and script exit status. |
| Missing Python runtime | Check the expected ABI's generated libraries and ZIP; regenerate rather than copying random binaries. |
| Candidate green, no artifact | Read candidate logs; latest version may not exceed bundled pins or feeds may already advertise it. |
| Publish fails at Fetch exact reviewed candidate with `false` | Verify candidate run success, correct workflow, repository, master branch and exact current commit. Rebuild/review if master advanced. |
| SHA-256 check fails | Use the digest of the exact unsigned index.json, not the ZIP digest. |
| Signing job skipped | Check master selection, explicit review confirmation and publication-enabled variable. |
| Signed sequence must increase | Inspect published signed feeds; do not downgrade or force equal-sequence publication. |
| Publish green, pin sync fails | Inspect PR permissions, required checks and whether master advanced; reconcile safely without re-publishing. |
| New engine not visible in installed app | Check channel, pinned public key, feed compatibility and active versus bundled inventory; store/iOS need a signed app update. |

## 8. Verification before distribution

From repository root:

```sh
dart pub get
dart analyze lib bin example test
dart test
python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
(cd app && flutter pub get && flutter gen-l10n && flutter analyze && flutter test)
```

On each intended native target, run the relevant architecture's native smoke
tests and confirm engine inventory, actual extraction/playback, signed-update
activation and rollback where applicable, ABI packaging and distribution
signing. Record the commit, runtime pins, run IDs, target, pass/skip/failure
counts and untested devices. Offline tests and a green build do not certify
production distribution.

## Related references

- [App development README](../app/README.md)
- [Android V8 runtime](architecture/ANDROID-V8-RUNTIME.md)
- [Android ABI packaging](architecture/ANDROID-ABI-PACKAGING.md)
- [Android standalone engine](architecture/ANDROID-MODULAR-ENGINE.md)
- [iOS runtime](architecture/IOS-JSC-RUNTIME.md)
- [Desktop build and runtime](architecture/MEDIA-EXTRACTION.md)
- [Engine update contract](architecture/ENGINE-UPDATES.md)
- [Engine release pipeline and review requirements](architecture/ENGINE-RELEASE-PIPELINE.md)
