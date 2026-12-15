# Phase 2.7.3B — iOS production engine lifecycle

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/IOS-JSC-RUNTIME.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/IOS-ENGINE-LIFECYCLE.md).


> Historical lifecycle validation of the pre-migration build. Current iOS
> development uses [system JavaScriptCore](../architecture/IOS-JSC-RUNTIME.md). The old native
> smoke and measured results do not establish the JSC candidate's safety.
> Signed iOS application updates remain the only update mechanism.

Production iOS ships yt-dlp and EJS updates inside a signed application update.
The installed application bundle supplies the entire extraction engine, including
the pinned CPython framework and linked QuickJS-NG. To recover from an engine
regression in a distributed build, ship reviewed known-good components in a
newer signed application build. The working production pins remain yt-dlp
2026.12.06, EJS 0.9.0, CPython 3.14.10 and QuickJS-NG 0.18.0.

## Implemented changes

- Runner exposes a read-only `status` call on
  `dev.tunehub/ios_engine_inventory`. The existing serial Python worker reads
  the actual imported yt-dlp and EJS versions, CPython's runtime version and
  the linked QuickJS-NG version. Runner also reports the installed app version
  and build number. The successful snapshot is cached for the process.
- Settings compares the observed versions to the Flutter copy of
  [runtime.lock.json](../../packages/tunehub_ytdlp/lib/runtime.lock.json). It
  displays the app build, bundled versions and verified active versions. A
  missing or mismatched native report keeps the bundled pins visible and marks
  the active engine unavailable. Upstream checks remain informational. A newer
  upstream release prompts users to update through their app distributor when a
  signed build is available. Install and rollback controls belong to the
  existing eligible Android and desktop paths.
- The [Xcode embed script](../../packages/tunehub_ytdlp/scripts/embed_ios_python.sh)
  checks prepared Python, QuickJS, yt-dlp and EJS version metadata against the
  shared lock. It derives the staged stdlib and EJS metadata paths from those
  pins and copies the same lock alongside the bundled Python adapter. The
  adapter uses that bundled lock on iOS and checks all four observed versions.
  A version mismatch fails extraction through the existing sanitized contract.
- CPython stays isolated and initializes at most once, on the existing
  serial worker. Its explicit import roots are the signed bundle's standard
  library, native extension markers and site-packages. Site customization is
  disabled. The process keeps the same interpreter and bundled selection for
  its lifetime. The next process after an application upgrade starts from the
  newly installed bundle.

## Reused functionality

The Flutter extraction channel, URL/cookie validation, response and error
contract, Python GIL lifecycle, QuickJS limits and shared EJS transport remain
in place. The existing build-host preparation scripts verify pinned upstream
artifacts. Settings keeps its Riverpod controller, bounded stable-release
metadata checks, schedule and preferences storage. The app update uses the
same bundle identity and settings schema. Android standalone and desktop use
their existing update mechanisms.

## Distribution policy

App Store, unlisted, Custom Apps, TestFlight, Ad Hoc, qualifying in-house
distribution, and eligible alternative distribution each use their respective
signed application update path. Applicable alternative distribution also
requires Apple Notarization. Apple applies limits to code that changes app
functionality, including conditions on interpreted code. Production Runner
provides a bundled extraction path and read-only inventory. The release build
has no engine installer, rollback loader, runtime download path or debug smoke
channel. [App Review Guidelines §2.5.2](https://developer.apple.com/app-store/review/guidelines/#software-requirements) ·
[Developer Program License Agreement §3.3.1](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) ·
[Phase 2.7.3A channel matrix](IOS-MODULAR-ENGINE-PLAN.md#verified-apple-policy-and-proposed-channel-decisions)

## Verification

| Check | Result |
| --- | --- |
| Dart core analysis and extraction-package analysis | Both reported no issues. Core tests passed 164. |
| Flutter analysis and tests | Analysis reported no issues. Tests passed 172, with one skipped. Includes native inventory mapping, each version mismatch or missing field, and signed-app Settings controls. |
| Relevant host Python | Passed 17 modular-package tests using OpenSSL 3, two adapter tests and two iOS Python trimming tests. The adapter fixture checks iOS lock selection and each version mismatch. |
| iOS Simulator build and existing extraction smoke | Passed on arm64 iPhone 18 Pro Simulator, iOS 27.2, Xcode 27.2. Existing `tool/ios_extraction_smoke.dart` reported `IOS_EXTRACTION PASS` with three SoundCloud and three YouTube Music runs. |
| Existing iOS Python smoke target | `tool/ios_python_smoke.dart` reported PASS for CPython, verified HTTPS, SoundCloud, native QuickJS, Python-to-QuickJS and EJS on the same simulator. |
| Production iOS release configuration | `flutter build ios --release --no-codesign --no-pub` built the arm64 device app. Both embedded lock copies matched the repository lock byte-for-byte. Runner contained the extraction and iOS inventory channels. The debug smoke and Android updater channels were absent from Runner. |
| In-place signed simulator upgrade | Passed between locally ad-hoc-signed builds `0.1.0 (1)` and `0.1.0 (2)` under the same isolated bundle ID, `dev.tunehub.ios273b.lifecycle`. Both bundles passed strict signature verification. |
| Apple-provisioned physical device build, launch and upgrade | **NOT RUN**. The available device was a simulator. No Apple signing identity, provisioning profile or distribution submission was used for this verification. |

An exploratory full host Python sweep before the new adapter case ran 45 tests
with one error in the unrelated Android packaging test. Xcode's Python 3.9.6
lacks `hashlib.file_digest`, which that packer requires. The focused 21-test
run above passed independently.

### Simulator upgrade evidence

The upgrade used a separate local checkout and the official yt-dlp 2026.12.12
source archive, verified against the release SHA-256 checksum. Only the
scratch runtime lock and isolated build identity changed. The first build
persisted automatic checks with a 72-hour interval through production
`SettingsStorage`. After terminating it, the simulator installed the second
bundle in place without uninstalling the first. The same probe then read the
preferences without rewriting them. Both builds ran the native CPython and
Python-to-QuickJS smoke methods and rejected an install call on the inventory
channel.

| Build | Bundled and active yt-dlp | EJS | CPython | QuickJS-NG | Stored preferences |
| --- | --- | --- | --- | --- | --- |
| 0.1.0 (1) | 2026.12.06 | 0.9.0 | 3.14.10 | 0.18.0 | Automatic, 72 hours |
| 0.1.0 (2) | 2026.12.12 | 0.9.0 | 3.14.10 | 0.18.0 | Automatic, 72 hours |

The successor launched with `PYTHONHOME` and `PYTHONPATH` pointing to a
writable app-container directory containing failing sentinel copies of yt-dlp,
the adapter and a site customization module. The native probe still reported
the successor's bundled versions and passed both smoke methods.

## Remaining for Phase 2.7.3C

- Verify initial launch, bundle contents, extraction and an in-place upgrade
  on an Apple-provisioned arm64 device using the intended distribution
  configuration. Verify code signatures on the distributed artifact and
  confirm settings survive the update under the same application identity.
- If the development-only modular lifecycle is separately scoped, apply the
  Phase 2.7.3A fixture gates in an isolated test target. Confirm applicable
  terms before a physical-device fixture experiment. Keep the production
  signed-app path as the distribution policy.
