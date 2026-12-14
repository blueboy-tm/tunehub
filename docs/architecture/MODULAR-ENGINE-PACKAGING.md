# Phase 2.7.1 modular engine packaging

## Current mobile architecture

Android's signed APK supplies ABI-specific native libraries and a hashed
`runtime.zip`. The ZIP contains both the fixed CPython standard library and
the yt-dlp and EJS packages under `lib/python3.14/site-packages`. The serial
worker prepares its app-private Python home and the JNI bridge initializes
isolated CPython once for the process. iOS's Xcode build copies the same pinned
packages into the app bundle's Python site-packages before signing. The
Objective-C bridge initializes CPython from that signed bundle. Desktop still
uses its existing standalone executable bundles, including the Python shipped
inside upstream yt-dlp and a separate Deno binary.

Android now uses `android/embedded_extract.py` with a scoped `v8` runtime
and EJS provider registration. iOS development now uses a separate system JavaScriptCore adapter. Both
require pinned yt-dlp 2026.12.06 and EJS 0.9.0 at baseline; Android additionally
pins Javet 6.0.2. Upstream EJS version and script hash checks remain active.
Both platforms retain their complete bundled engine packages. The integrated iOS WebKit worker is available in Debug/Profile/Release; public distribution remains gated by native/resource validation. Android extraction runs in its private same-UID service. See [iOS runtime](IOS-JSC-RUNTIME.md) and [Android process](ANDROID-EXTRACTION-PROCESS.md).

## Package and measurements

The numbers below are historical pre-V8 baselines, not the size of the new APK.

The separate package contains yt-dlp, EJS, Python package metadata and
upstream licenses. CPython, V8/Javet on Android (system JavaScriptCore on iOS), OpenSSL, SQLite, native bridges and
TuneHub's Python adapter stay with the app. The mobile source hashes are shared
with existing Android and iOS preparation scripts through `runtime.lock.json`.

| Artifact | Bytes |
| --- | ---: |
| Official yt-dlp source tarball | 6,032,978 |
| Official EJS wheel | 48,415 |
| Modular engine ZIP | 3,011,698 |
| Canonical manifest and detached signature | 780 |
| Total verified transfer | 3,012,478 |
| Android x64 full runtime ZIP | 8,714,542 |
| Android x64 experimental fixed-only ZIP | 5,618,990 |
| Android ARM64 full runtime ZIP | 8,626,298 |
| Android ARM64 experimental fixed-only ZIP | 5,530,746 |

Two builds from the same pinned inputs on the Linux host with zlib 1.3.1
produced identical ZIP and manifest bytes. The fixed-only comparisons were actual scratch ZIPs
made from the packaged Android assets after removing the engine namespaces
and their separate license files. The APK still uses the full runtime ZIP.
ZIP compression reproducibility across different zlib builds is outside the
measured result. Pin the build image and compression toolchain in CI.

To reproduce the host build using the already populated Android download cache:

```sh
python3 packages/tunehub_ytdlp/scripts/modular_engine.py build \
  --source-cache app/android/.generated/python-downloads \
  --output app/build/modular-engine-candidate --sequence 1
```

The output directory must be new. The command checks the reviewed upstream
SHA-256 pins, stages the deterministic ZIP and manifest together, and publishes
an unsigned candidate. Missing inputs fail locally. The package validator
reads bounded data without importing code or extracting to the filesystem.
It rejects path traversal, aliases, duplicate names, file-as-parent paths,
symlinks, native or executable files, unexpected top-level packages, and
oversized or inconsistent entries.

For a future candidate, pass a reviewed build-host copy of the lock with
`--runtime-lock` before the subcommand. Advance the yt-dlp and EJS source
pins in that copy and retain the target app's fixed runtime and bridge tuple.
The app's compiled fallback lock remains the source for its bundled engine.

## Compatibility manifest and trust

The versioned manifest is canonical UTF-8 JSON, with sorted keys, compact
separators and one trailing LF. The detached Ed25519 signature covers these
exact bytes. The approved key must come from a trusted channel outside the
package. The host verifier uses OpenSSL 3 and accepts a PEM public key.
The manifest includes:

| Field | Meaning |
| --- | --- |
| `kind`, `schema` | `tunehub.modular-engine`, version 1 |
| `channel` | `android-v8-standalone` |
| `sequence` | Positive release sequence, scoped to the channel |
| `components` | Exact yt-dlp and EJS versions |
| `runtime` | Exact CPython and Javet versions and TuneHub bridge protocol `embedded-v8-v1` |
| `payload` | Fixed archive filename, compressed byte count, SHA-256 |
| `upstream` | Exact official asset URLs and verified upstream SHA-256 digests |

Verification checks the signature before accepting manifest metadata, then
checks the channel, compatibility tuple, archive checksum and contents. It
compares the source versions and EJS wheel metadata with the manifest. It
also checks the EJS major/minor series accepted by yt-dlp, verifies both
packaged solver files against upstream's SHA3-512 pins and confirms the
expected EJS base provider and registration interfaces exist. An EJS patch can pass with the same
yt-dlp version if upstream accepts the scripts and the signed manifest
approves the exact wheel.

For the baseline candidate, the yt-dlp tarball matched the signed checksum
list under the key published at the official release tag, fingerprint
`AC0CBBE6848D6A873464AF4E57CF65933B5A7581`. The EJS wheel matched its published
GitHub release asset digest, and the two EJS script hashes matched yt-dlp's
vendor pins. The TuneHub signature smoke used an ephemeral test key.
Production verification will require an app-pinned TuneHub public key.
[yt-dlp release checksums and key](https://github.com/yt-dlp/yt-dlp#release-files) ·
[yt-dlp 2026.12.06 release](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.06) ·
[EJS 0.9.0 release](https://github.com/yt-dlp/ejs/releases/tag/0.9.0)

For a separately approved artifact, run:

```sh
python3 packages/tunehub_ytdlp/scripts/modular_engine.py verify \
  --package /path/to/approved-package \
  --signature /path/to/engine-manifest.sig \
  --public-key /path/to/trusted-tunehub-public.pem
```

The host verifier validates the sequence format. Android standalone persists
the highest accepted sequence and checks the APK's trust anchors and
revocations. Rollback is restricted to the previous verified local engine
or the permanent bundle.

## Loader and distribution policy

The Android APK fixes the distribution capability, and the native installer
and loader enforce it independently of Settings. On a fresh process the
loader verifies the manifest and immutable engine directory before importing
either package. A scoped finder resolves yt-dlp and EJS from the same verified
root while preserving the standard library's import paths. App-private
staging and the atomic journal keep the previous engine and bundled fallback
available without interrupting extraction.

The fixed adapter receives the manifest's approved versions and checks the
actual module origins and versions during the startup trial. If initialization
fails after imports begin, the app retires that interpreter and recovers on a
fresh process. Flutter hot restart and Activity recreation keep the current
native CPython instance alive.

| Channel | Policy |
| --- | --- |
| Desktop standalone | Existing app-approved full runtime imports and rollback. A separate desktop source loader would require its own compatibility work. |
| Android standalone / GitHub | Signed interpreted-only packages activate at a safe native process restart. |
| Android Google Play | Signed application releases for engine changes. Play has a conditional interpreter exception and still applies its policies to runtime-loaded Python and JavaScript. TuneHub has no channel-specific compliance confirmation for this updater. |
| iOS development | Controlled experiments belong in a development-only build. Test against the signed bundled fallback with Xcode and device tooling. |
| iOS App Store | Signed application releases for engine changes. App Review guideline 2.5.2 restricts downloading code that changes app functionality. |

Channel eligibility belongs in trusted build and native configuration.
Preferences can control checks and prompts. Settings shows the
approved available version and signed payload size, active and bundled
versions, previous verified version, pending restart, rollback availability
and distribution restrictions from the current controller.
[Google Play Device and Network Abuse policy](https://support.google.com/googleplay/android-developer/answer/16559646) ·
[Apple App Review guideline 2.5.2](https://developer.apple.com/app-store/review/guidelines/#software-requirements)

## Historical candidate release pipeline proposal

The implemented workflow is documented in [Engine release pipeline](ENGINE-RELEASE-PIPELINE.md); this section is design history, not current instructions.

A manually dispatchable GitHub Actions candidate job can query the official
stable releases, then wait for a matching yt-dlp/EJS pair. Fetch the selected
assets from the two official repositories. Verify the yt-dlp checksum
signature against an independently pinned upstream key fingerprint. Verify
EJS release provenance using the official asset digest and require a project
attestation where available. Recording those results in a reviewed
build-host lock keeps the existing approval approach. Build from the lock,
repeat the package build to check reproducibility, and run offline tests of
the bridge and upstream hooks on supported Android targets. Attach the test
report, measured package size and unsigned manifest to the candidate.

A separate protected environment should require explicit reviewer approval of
the exact candidate digest and compatibility evidence. Its signing job should
use a protected key service, verify the approved digest before signing and
reverify the signed result with the expected public trust root. A separately
authorized release job may publish only those approved bytes through the
standalone channel. Candidate detection may be scheduled later. Signing and
publishing remain approval-gated.

## Validation boundary

Python tests cover deterministic generation, missing or substituted sources,
wrong signing keys, edited and truncated metadata, incompatible runtime and
engine versions, hostile archive entries, and interrupted candidate staging.
The Linux host also imported the actual package in isolated host CPython
3.14.4 and confirmed the previous runtime's hook shape and offline EJS resource
loading. That historical result does not validate the new V8 provider. That probe exercises neither the native bridge nor CPython 3.14.10
in the target mobile process. This phase provides build-host packaging and
verification. The subsequent Android standalone implementation adds the
runtime downloader, Settings integration, verified native activation, and
rollback. Its emulator tests exercise restart and failed initialization.

[Phase 2.7.2](ANDROID-MODULAR-ENGINE.md) describes the Android standalone
installer, activation journal, native compatibility probe, and release gates.
