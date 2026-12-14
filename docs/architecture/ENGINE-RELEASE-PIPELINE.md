# Engine release pipeline

The client contracts remain unchanged. Android standalone uses
`engine-android-v8-standalone/{engine-manifest.json,engine-manifest.sig,engine.zip}`.
Desktop uses `engine-desktop-stable/runtime-<target>.{json,sig,tar}`.
The five desktop payloads cover Linux x64/arm64, Windows x64/arm64 and
macOS universal (both native architectures). iOS and store Android retain
signed-app updates. After both feeds publish successfully, the approved workflow verifies and syncs the reviewed bundled runtime lock through a lock-only PR (see [engine updates](ENGINE-UPDATES.md)). Candidate generation itself never edits the committed lock.

## Candidate generation (no production secrets)

`.github/workflows/engine-candidates.yml` runs on relevant branch pushes and
can run on the default branch daily or via workflow_dispatch. It runs the
existing Python regression suite plus the release-format tests. It queries the
stable yt-dlp release and ignores releases no newer than the bundled version.
Once both feeds advertise the current version it skips redundant builds unless
an expected version is explicitly supplied. Feed titles are an optimization,
not a trust input. GitHub scheduled and manual dispatch workflows require the
workflow file on the default branch. Pull requests run regression checks, not candidate publication. Candidate generation follows the workflow's configured push/schedule/manual triggers.

The candidate builder checks the upstream signed SHA-256 list against the
existing independently reviewed yt-dlp GPG fingerprint
`AC0CBBE6848D6A873464AF4E57CF65933B5A7581`. It updates only the yt-dlp
version and corresponding signed asset digests in a scratch copy of the lock.
Deno, EJS, CPython, Android V8/Javet and the bridge contract remain pinned. If a new
stable version needs an incompatible EJS or runtime combination, the existing
Android builder rejects it; do not automatically advance those pins or bypass
the compatibility checks. Review the combination before retrying.

The existing `modular_engine.build` creates the Android package twice and
compares the bytes. The existing `prepare_runtime.prepare` builds each desktop
layout from verified upstream assets; the release wrapper creates a deterministic
regular-file USTAR archive with `manifest.json` first and verifies the file
inventory and hashes. Unsigned desktop schema-2 approval templates omit only
`key_id`, which is added from the configured public key during signing.
Sequences are derived from stable version dates (`YYYYMMDD * 10000 + revision`),
so rebuilds cannot silently advance a version's release sequence.

The `engine-candidate` Actions artifact contains `reviewed-lock.json`, both
channels' files and an `index.json` binding the exact files to SHA-256 digests.
Its index digest appears in the job summary. Native compatibility is **NOT RUN**
by this build-host job. No production signing or publication occurs here.

Run offline format tests locally:

```sh
python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p test_engine_release.py
```

To prepare an unsigned candidate locally (downloads official assets and may
use considerable disk space):

```sh
python3 packages/tunehub_ytdlp/scripts/engine_release.py candidate \
  --output /tmp/tunehub-engine-candidate
```

Requires Python 3.11+, GnuPG and OpenSSL 3. CI uses Ubuntu 24.04; its hosted
runner image is not a bit-for-bit pinned compression environment. Reproducibility
is checked within each build, not promised across runner image changes.

## Protected signing and publishing

`.github/workflows/engine-publish.yml` is deliberately disabled by default.
Before enabling it, the release owner must complete native compatibility,
licensing/source-distribution review and trust provisioning. Do not share
private key material through chat, commit it, or put it in an artifact.

Configure two distinct Ed25519 trust domains. Use the public key that the
production application will actually pin, not an ephemeral test key.
Repository variables:

- `TUNEHUB_DESKTOP_PUBLIC_KEY`: Base64 raw 32-byte Ed25519 public key, the
  same value as the app's `TUNEHUB_DESKTOP_ENGINE_KEYS` build definition.
- `TUNEHUB_ANDROID_PUBLIC_KEY`: Base64 DER SPKI Ed25519 public key, the same
  value as the standalone APK's `TUNEHUB_ENGINE_PUBLIC_KEYS` build setting.
- `ENGINE_PUBLICATION_ENABLED`: keep unset or false until owner approval.

Create protected environments `engine-signing` and `engine-publishing` restricted
to the trusted default branch. Configure reviewer protection where available;
check your repository plan and permissions. In `engine-signing` only, set
`TUNEHUB_DESKTOP_PRIVATE_KEY` and `TUNEHUB_ANDROID_PRIVATE_KEY` to the matching
private PEM keys. Keep offline recovery copies. Publishing has no private keys.
The normal candidate job has no signing secrets or repository write permission.

After the workflow is on the default branch and the exact candidate was
reviewed, the owner may enable publication and manually dispatch the publish
workflow on that branch, specifying the successful candidate run ID and exact
`index.json` SHA-256 and confirming the native/licensing review. The signing
job requires the same repository, default branch, workflow path and exact
commit SHA as its candidate. It checks the inventory, all hashes, compatibility
and private/public key matching, signs detached Ed25519 approvals, re-verifies
them and writes a separate signed artifact. The publishing job independently
checks the signed artifact and public-key signatures before updating the two
fixed release tags. It preflights both existing feeds, validates their signed
sequences and refuses downgrade, replay, unexpected assets, draft or immutable
existing releases. Initial releases are assembled as drafts.

Existing GitHub release assets at fixed names cannot be replaced atomically.
Payloads are uploaded before signatures and approvals; temporarily mismatched
assets must fail closed at clients. If a replacement partially fails, pause
publication and inspect/repair the feeds using the exact reviewed signed bytes.
The workflow does not delete releases, roll back a signed sequence, or bypass
immutable-release protections. Existing immutable tags require an explicit
owner decision about the distribution mechanism. Public unauthenticated release
access is needed by the existing app downloader. Repository privacy and release
asset availability have not been independently verified.

## Bundled lock synchronization

The post-publication job re-verifies the reviewed lock and upstream checksums, runs offline regressions, opens a lock-only PR against the default branch and attempts a normal merge with expected head. GitHub Actions must be permitted to create PRs. Branch protection or an advancing base can block it; never bypass protection. No signing keys enter this job. Publication is not undone if lock sync fails. The complete production workflow has not been independently exercised since this integration. An existing equal-sequence desktop feed may block the first V8 feed bootstrap; do not republish/downgrade a sequence to fix it. Review the actual feed and workflow before dispatch.

## Verification and limitations

- Eight offline Python release-format, inventory and Ed25519 tests passed in
  the implementation environment. Both workflow YAML files parsed.
- Real upstream candidate construction, GitHub Actions execution, protected
  signing job, published feed, native execution of release candidates and
  production macOS Gatekeeper/notarization: **NOT RUN** in that environment.
- Production signing and publication remain owner-approved; candidate detection
  is scheduled, and client installation is automatic after an approved release
  is published. Unattended production signing is not enabled by this change.
- Native ARM64 Android, Linux/Windows supported architectures, Intel macOS and
  notarized macOS remain final verification gates. Review applicable upstream
  license/source redistribution obligations before any public engine release.

## Final verification — development milestone

### Verified candidate

- Commit: a9ffe0ead00b5373458d3404cd1528347fa9e49b
- GitHub Actions run: 49173610649
- Artifact ID: 16700528117
- Bundled yt-dlp: 2026.12.06
- Candidate yt-dlp: 2026.12.12
- Release sequence: 202612120000
- EJS: 0.9.0
- Deno: 2.9.9
- Candidate index SHA-256:
  80460e601c1862cd5e8cf483d987f63f80bac5cfc8a3df66b84667bae4b15cf1

### Verification results

- GitHub Actions: all 56 Python regression tests passed.
- All six platform packages were successfully generated.
- The actual candidate was signed locally using separate temporary
  Ed25519 keys. All six detached signatures were produced.
- Linux x64: native bundled and candidate binaries executed successfully.
- Linux x64: all 17 desktop downloader fixture tests passed.
- Linux x64: real signed candidate automatic HTTPS installation,
  native execution, rollback and anti-replay passed.
- Android x86_64 emulator: real CI package staging, activation,
  restart persistence, bundled restoration and anti-replay passed.
- Android x86_64 emulator: automatic HTTPS delivery using the actual
  application scheduler and native downloader passed, including HTTP
  503 recovery, retry, signed metadata verification, staging,
  restart activation, restoration and replay prevention.
- Android HTTPS verification used an isolated test APK and temporary
  local TLS configuration. Production source files were restored.

### Production readiness

The implementation and available-host development verification are
complete. Production readiness is not yet certified.

Production public keys and protected environments were configured
by the repository owner. Private production keys remain offline.
Publication remains disabled.

Outstanding release gates:

- Native Linux ARM64 and Windows x64/ARM64 verification.
- Native Intel macOS and real macOS candidate verification.
- Production macOS signing, notarization and Gatekeeper behavior.
- Physical Android ARM64 and signed physical iOS verification.
- Linux process-restart persistence and online extraction smoke tests.
- Upstream redistribution and license review.
- Protected production signing and actual GitHub release publication.
- Production HTTPS feed verification with release application builds.

These gates are deferred to production release preparation and do not
block continued application development.
