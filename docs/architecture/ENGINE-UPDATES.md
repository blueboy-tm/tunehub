# Engine updates — current development contract

Settings reads the engine inventory through Riverpod, independently of Discovery
and extraction. The shared [runtime lock](../../packages/tunehub_ytdlp/lib/runtime.lock.json)
provides expected bundled versions. Desktop inventory also reads the installed
manifest and reports the selected runtime and its verification status. The desktop
yt-dlp executable includes its own Python; TuneHub tracks the separate CPython
version only on mobile. A mobile inventory reports the versions packaged in the app.

Manual and automatic informational checks query the
[official yt-dlp stable release endpoint](https://docs.github.com/en/rest/releases/releases#get-the-latest-release).
Automatic checks run while TuneHub is open, every 24 hours by default, with a
configurable 6-hour to 7-day interval. Checks share one pending request and retain
the last sanitized result in memory for the session. Manual checks share a
30-second freshness window. The client caps response size and total request
duration, uses standard TLS verification, and follows no redirects. A failed check
retains the previously seen version and reports the failed attempt. Extraction
does not query the releases endpoint.

An upstream version is informational until its exact desktop component set is
approved for the current target. Store Android, iOS and sandboxed macOS builds
obtain engine changes through signed app updates. Eligible Android standalone builds check
their own release endpoint for signed modular engine offers. See the
[Google Play executable code policy](https://support.google.com/googleplay/android-developer/answer/16559646)
and [Apple App Review guidelines](https://developer.apple.com/app-store/review/guidelines/#software-requirements).

## Automatic bundled pins after approved publication

The Publish approved engine workflow validates the reviewed lock against
upstream signed checksums and unchanged compatibility pins. Only after both
signed feeds publish successfully does a separate sync-bundled-pins job apply
that lock, run offline regressions and open and immediately merge a lock-only
PR to the default branch. The original approval covers this update. No
signing secrets are passed to the PR job.

Repository Actions settings must allow GitHub Actions to create pull requests.
Required checks/reviews or rulesets may block the normal merge: the job fails
visibly and never bypasses protection. The workflow token may not trigger
independent PR CI; regression runs explicitly before PR creation. A changed
default branch stops automatic merge unless the exact pins are already present.
Publication is not rolled back if the later PR fails; resolve the PR or rerun
the failed sync job. The workflow is integrated on the default branch after PR #11; the complete production signing/publication and lock-sync path still needs end-to-end validation. iOS still requires a new signed application build.

## Updating bundled yt-dlp pins (build host)

Install Python 3 and GnuPG (on macOS, `brew install gnupg`). From the repository root:

```sh
python3 packages/tunehub_ytdlp/scripts/update_runtime_pins.py --yt-dlp 2026.12.12 --dry-run
python3 packages/tunehub_ytdlp/scripts/update_runtime_pins.py --yt-dlp 2026.12.12
git diff -- packages/tunehub_ytdlp/lib/runtime.lock.json
```

The updater accepts an explicit stable upstream release and reuses the engine
release pipeline's GPG verification against its pinned upstream fingerprint.
It updates the shared version, mobile source digest and every desktop yt-dlp
asset digest together, or leaves the lock untouched on failure. Deno, EJS,
Python, certifi and JS bridge pins remain unchanged. Compatibility and native
smoke tests are still required; the command neither signs nor publishes a
release, nor changes installed engines.

For iOS, after preparing the normal Python/EJS prerequisites, run
`bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh` and rebuild the
signed app. Android and desktop require their respective build preparation
and smoke tests before distributing the new bundled version.

## Approving and installing a desktop runtime

The steps below describe app-approved folder imports. The store also accepts
[independently signed desktop approvals](DESKTOP-SIGNED-RUNTIME.md). Settings
offers [manual signed downloads](DESKTOP-RUNTIME-DOWNLOADER.md) and
[automatic signed updates](DESKTOP-AUTOMATIC-UPDATES.md) on Linux and Windows builds
configured with a TuneHub release public key.

The checked-in macOS app uses App Sandbox. macOS applies quarantine to
app-created executables and denies the updater's quarantine writes. Settings
uses the signed application update policy before downloading an engine. It
still verifies and displays the installed runtime and offers rollback for
an existing managed engine. The desktop package retains signed archive
verification and store support for release tooling and native fixtures.

1. Review official release provenance and hashes from the pinned upstream
   repositories. The [yt-dlp release project](https://github.com/yt-dlp/yt-dlp#release-files)
   publishes signed SHA-256 checksum metadata. Prepare the full runtime tree
   with `prepare_runtime.py` against the reviewed build-time pins.
2. Validate the exact set of yt-dlp, Deno and EJS versions and run the native
   smoke checks for each target. In the app's trusted `desktop_updates` list,
   add an entry with `target`, `manifest_sha256`, `yt_dlp_version`,
   `deno_version` and `ejs_version`. The digest covers the exact bytes of
   `manifest.json`, which pins every executable and dependency. A universal
   macOS entry must cover both Deno binaries. Ship the approval in the trusted
   application bundle. The current list is empty pending a reviewed successor.
3. Distribute the prepared tree through the normal release channel. When an
   approved successor is available, Settings accepts the full path to its local
   prepared folder on supported desktop builds. The app must have read
   access to the path.
4. The desktop store verifies the source and staged copy, publishes an immutable
   version directory, then atomically renames a flushed activation record into
   place. Extraction, activation and rollback share a lease. A caller timeout
   keeps the lease until the yt-dlp process exits. A missing or corrupt active
   runtime falls back to the verified previous runtime or installed app bundle.
   Settings offers rollback when a managed runtime is active.

Release API metadata and the input folder cannot authorize new code. Paths from
the manifest must match the supported runtime layout and remain inside its tree.
The store bounds input size, rejects unexpected files and symlinks, and checks
the full managed tree before use. The app supplies the allowlist and any keys
used to verify independent approvals.
The mechanism assumes an intact app and its OS-protected data area.

Interrupted imports leave the prior journal intact and incomplete staging trees
are ignored and removed on the next installation or rollback.
[Desktop cleanup](DESKTOP-AUTOMATIC-UPDATES.md#runtime-retention) preserves
versions needed for extraction, rollback and recovery. Desktop downloads use
the same store and lease. Trust policy comes from the app build. Atomic
publication covers process interruption. No stronger power-loss durability
is asserted.

## Signed mobile updates

The iOS JavaScriptCore candidate uses the OS framework and a pinned adapter
protocol, not a downloadable runtime. Release device evaluation is enabled; public distribution validation remains pending. See [IOS-JSC-RUNTIME.md](IOS-JSC-RUNTIME.md).

Store Android builds and iOS update the engine through the app distributor.
Android standalone builds with an APK-pinned trust key can also install the
[signed modular engine](ANDROID-MODULAR-ENGINE.md). Both platforms keep their
build-time packaged Python, yt-dlp, V8/Javet and EJS as a fallback. iOS uses
the installed bundle directly. On Android the signed APK provides the runtime
ZIP and digest. After the current packaged
runtime is activated and Python starts, the serial worker prunes obsolete,
strictly named runtime directories and interrupted staging directories within
its dedicated no-backup directory. It leaves the active runtime and unrelated
data intact. The debug integration test verifies this lifecycle without any
media-provider request.

## Validation

Run root `dart analyze` and `dart test`, then app `flutter analyze` and
`flutter test`. The app's update tests use a fake clock, fake release endpoint
and inert runtime fixtures. Run the package's Python tests with
`python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'`.

For the Android cleanup smoke test, run from `app` with an isolated Android
test device or emulator:

```sh
flutter test integration_test/android_runtime_update_test.dart -d <device>
```

## Modular engine packages

[Phase 2.7.1](MODULAR-ENGINE-PACKAGING.md) records the separate interpreted
engine format, measured transfer size and build-host signature verification.
[Phase 2.7.2](ANDROID-MODULAR-ENGINE.md) implements Android standalone
installation, verified native activation, and rollback at process restart.
