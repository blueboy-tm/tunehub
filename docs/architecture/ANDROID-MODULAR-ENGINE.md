# Phase 2.7.2 Android standalone engine updates

## Build policy and signing

The Android APK's compiled channel controls both the installer and cold-start
loader. `store` is the default. Play and iOS continue to use signed app
updates. `standalone` enables verification only when the signed APK embeds at
least one Ed25519 public key. `test` has a separate application ID and enables
the fixture inbox. It takes the same verification, staging and activation
paths as standalone. Use an ephemeral key for that build.

| Build environment setting | Meaning |
| --- | --- |
| `TUNEHUB_ENGINE_CHANNEL` | `store`, `standalone` or `test` |
| `TUNEHUB_ENGINE_PUBLIC_KEYS` | Comma-separated Base64 DER SubjectPublicKeyInfo public keys (Ed25519) |
| `TUNEHUB_ENGINE_REVOKED` | Comma-separated lowercase SHA-256 manifest or ZIP digests rejected at every verification |
| `TUNEHUB_ENGINE_MIN_SEQUENCE` | Lowest approved release sequence, default 1 |

Production key provisioning and publishing are release-owner actions. The app
uses the Phase 2.7.1 exact manifest bytes and detached 64-byte signature, with
OpenSSL's Ed25519 verifier from the fixed CPython library. It validates the
manifest schema, channel, fixed runtime versions, bridge protocol, release
sequence and source URLs. The installer pins the ZIP's size and SHA-256, checks
both ZIP headers, and accepts only bounded regular package and license files.
It rejects executable modes, symlinks, duplicate and case-aliased paths, and
anything outside the package namespaces.

For key rotation, ship an app adding the next public key before using that
key for releases. A subsequent signed app can remove a compromised key,
raise the sequence floor or reject a specific manifest or archive. Every
cold-start or rollback verification uses the current APK's trust policy.
Devices require that signed app update to learn new revocations. The on-device
journal remembers the highest staged sequence. It rejects replayed installs
even after rolling back. Rollback can select the previously verified local
engine or the permanent bundle. Clearing app data resets the local sequence
to the APK floor.

## Download and activation

The V8 app accepts the new signed channel `android-v8-standalone` with
`python=3.14.10`, `javet=6.0.2` and `bridge_protocol=embedded-v8-v1`.
Old signed packages are incompatible; the existing journal keeps its sequence
floor and the loader recovers to the bundled engine if no compatible previous
package exists. Never reset the journal to migrate. Legacy clients retain their
old feed; no new native runtime is distributed by either update channel.

The existing Settings controller checks the approved GitHub release tag
`engine-android-v8-standalone` in `blueboy-tm/tunehub`. The app uses only the
three fixed asset names from Phase 2.7.1. HTTPS redirects can target the two
GitHub release asset hosts. Standard Android TLS validation remains in effect.
The native update worker reports progress and cancellation independently of
the Python worker. Download and verification take place in an app-private
staging directory. The lifecycle is exposed as downloading, verifying,
staged, pending restart, trial activation, active, rollback required, or failed.
Bundled is the initial state. Cancellation before publication discards staging.
A cold-start cleanup prunes abandoned staging directories and keeps the active,
previous and pending packages plus any package pinned by the current process.

The native loader captures its selection once per dedicated extraction process,
independently of Flutter or Activity recreation. The private service is the
sole owner of the durable journal and update worker; see
[ANDROID-EXTRACTION-PROCESS.md](ANDROID-EXTRACTION-PROCESS.md). Before candidate imports, it re-verifies the
signed ZIP against the stored files and commits a trial record using Android
AtomicFile with a directory sync. CPython stays isolated. The trusted adapter
registers a finder for only the two top-level packages rather than changing
global import paths. It checks actual package origins, versions and the scoped
V8 EJS provider contract. The offline probe verifies upstream EJS hashes and evaluates the
packaged EJS library and core in embedded V8. The runtime is confirmed only
after that probe succeeds.

If initialization fails after candidate imports begin, the process retires its
interpreter and requests a restart. No provider request participates in the
activation decision. If the extraction process exits mid-trial, the next extraction process recovers
from the journal to a previous verified package or the bundle. Install, rollback and restore now request an idle extraction-process reload.
The current interpreter is never replaced in place. TuneHub does not close
its UI or player to activate an update. If reload fails, the durable pending
selection is preserved for a later attempt. Unexpected worker termination can
also apply a pending change. The storage and Python workers retain process ownership
over the selected files, and cleanup never reaches the app's other folders.

An uncertain journal commit suspends journal writes and package cleanup.
Recovery reloads the journal, syncs its directory, and verifies stable read-back
against the prior verified record or the attempted record. An observed newer
record cannot be replaced by the older one during recovery. Install, activation,
and rollback derive their next state from the recovered record. If recovery
cannot be verified, the store preserves the packages and refuses mutations.

## Local validation

Build the test APK with the public half of a temporary key and the `test`
channel, and prepare `fixture-1` and `fixture-2` with the Phase 2.7.1 packager.
The emulator harness requires genuine upstream yt-dlp 2026.12.06 and
2026.12.12 with EJS 0.9.0 and creates separate signed negative test fixtures.
Run it on a dedicated x86_64 emulator. It resets only the isolated test APK's
app data per run and uses extraction-process restarts for the version changes. It also verifies
that the main UI PID survives termination of the native worker.
For a connected test phone, pass `--allow-physical-device`. If the phone
restricts `pm clear`, also pass `--fresh-install` to reinstall the isolated
`dev.tunehub.app.enginetest` package.

```sh
python3 app/tool/android_modular_engine_smoke.py \
  --device emulator-5556 --apk /tmp/engine-test.apk \
  --fixtures /tmp/engine-fixtures --fixture-signing-key /tmp/ephemeral-test.pem
```

Phase 2.7.4 release blockers include provisioning the production engine
signing key and pinning its public key in the standalone APK, configuring
production APK signing, and validating HTTPS delivery of an approved GitHub
release through the production downloader. Local fixture tests exercise the same
installer, transfer limits, cancellation, cryptography, native probe, journal
and rollback paths without publishing artifacts or contacting media providers.

Run the deterministic finish-write, directory-sync, and read-back fault tests
from `app/android` with:

```sh
./gradlew :app:testDebugUnitTest --tests 'dev.tunehub.app.DurableEngineJournalTest' -Ptarget-platform=android-x64
```
