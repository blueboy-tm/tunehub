# Phase 2.7.4A — Desktop signed runtime trust

A desktop app built with TuneHub release public keys can accept an independently
signed approval for a locally prepared runtime. Subsequent approvals can be
issued between app releases. The build's bundled runtime pins and existing
`desktop_updates` entries stay independent of this trust path. The default
build ships an empty key set. This phase uses temporary fixture keys.

## Release approval

`runtime-approval.json` is a flat UTF-8 JSON object with lexicographically
sorted keys, compact separators, and exactly one trailing LF. The detached
`runtime-approval.sig` is the raw 64-byte Ed25519 signature over the exact
JSON file bytes. The verifier limits the JSON to 4 KiB, enforces the exact
schema and field types, and checks the canonical form before accepting signed
metadata. The Dart [cryptography package](https://pub.dev/packages/cryptography/versions/2.9.0)
provides cross-platform Ed25519 verification. The existing `crypto` package
continues to calculate SHA-256 digests.

| Field | Schema 1 meaning |
| --- | --- |
| `channel` | `desktop-stable`. Uses a dedicated desktop trust namespace and key set. |
| `deno_version`, `ejs_version`, `yt_dlp_version` | Exact versions in the existing runtime manifest. The signer approves this reviewed component combination. |
| `key_id` | Lowercase SHA-256 of the raw 32-byte Ed25519 public key. |
| `kind` | `tunehub.desktop-runtime-approval`. |
| `manifest_schema` | Existing `manifest.json` schema 1 for Linux and schema 2 for Windows and macOS. |
| `manifest_sha256` | Lowercase SHA-256 over the exact existing `manifest.json` bytes. That manifest pins every runtime file. |
| `runtime_protocol` | `desktop-cli-v1`, the TuneHub desktop extraction CLI and layout compatibility contract. |
| `schema` | Integer `1`. |
| `sequence` | Integer from 1 through 2^53 − 1. A release uses one desktop channel sequence across its target approvals. |
| `target` | `linux-x64`, `linux-arm64`, `windows-x64`, `windows-arm64`, `macos-x64`, `macos-arm64`, or `macos-universal`. |

Targets must match the running desktop ABI. A universal macOS approval is
accepted on either macOS ABI and covers the same universal manifest, including
both Deno executables. The manifest target, layout, three declared versions
and file hashes must match. A new incompatible CLI contract requires a new
compatibility value and supporting app build. Greenlighting an upstream
version by itself has no effect on this trust decision.

## Application-owned keys and policy

The normal `DesktopRuntimeStore` constructor reads compile-time
`--dart-define` values:

- `TUNEHUB_DESKTOP_ENGINE_KEYS` contains comma-separated, padded Base64 raw
  Ed25519 public keys. Each must decode to 32 bytes.
- `TUNEHUB_DESKTOP_ENGINE_REVOKED_KEYS` contains comma-separated lowercase key
  fingerprints. Rotation can add a new key alongside the current key, then
  remove or revoke the old key in a signed application release.
- `TUNEHUB_DESKTOP_ENGINE_REVOKED_DIGESTS` contains comma-separated lowercase
  SHA-256 digests of approval JSON or runtime manifests. Manifest revocation
  also applies to managed app-approved imports.
- `TUNEHUB_DESKTOP_ENGINE_MIN_SEQUENCE` is the minimum acceptable signed
  sequence, default 1. A newer build can raise the recovery floor.

Production app composition uses the build configuration. The explicit
`DesktopRuntimeTrust` constructor supports local tools and fixture tests.
Feeds, settings and package files cannot supply keys or modify policy.
Selection and rollback use the running app's current key set, revocations,
compatibility contract and sequence floor. Devices receive trust policy
changes through an application release.

## Store integration and recovery

Call `DesktopRuntimeStore.installSigned(source, approval: bytes,
signature: signatureBytes)` with a prepared directory containing the
existing `manifest.json` and its exact runtime tree. Pass the approval and
signature separately from that tree. The store authenticates the approval
under the existing exclusive lease, verifies the source with
`BundledRuntime.load`, copies the bounded tree to same-volume staging, and
verifies the staged payload again. The signed installation directory contains
a `runtime/` tree and sibling copies of the original approval and signature.
The copies remain outside the executable tree so existing strict manifest
inventory checks still apply.

Publication uses the existing activation journal and rename to a new generation.
Signed journal records use schema 2 and the filename
`activation-<generation>-signed.json`. They commit active and previous
selections together with the highest accepted signed sequence and yt-dlp
version. Existing schema 1 journals and app-approved installs remain
supported. Legacy installs and rollback carry forward any signed high-water
mark. A signed install must advance the high-water sequence and yt-dlp
version and be newer than the active and bundled versions. Explicit rollback
may select a previously approved runtime that still satisfies the current
trust policy and bundled baseline. It retains the high-water marks, so old
signed approvals cannot be reinstalled after rollback or restart.

The store reauthenticates both sidecars and checks the bounded manifest,
complete file set, file types, permissions, sizes and filesystem change
metadata before each selection under the existing extraction lease. Startup
warms a process-local verification snapshot. Full SHA-256 verification is
required for the first managed selection in a session, after publication or
rollback, and whenever the snapshot differs. Installation and rollback
continue to use full verification. A read-only release offer check may reuse
the same snapshot; publication does not. A concurrent extraction waits for
startup verification and then acquires its own execution lease. No verification result
is persisted to disk, and startup makes no provider requests.

This deliberately narrows the prior per-selection content-verification
model: filesystem metadata is not a cryptographic proof of unchanged bytes.
The optimization assumes the app-owned immutable installation is not being
actively modified by a local attacker capable of preserving or forging file
metadata (including on filesystems with coarse timestamps). It detects
ordinary modifications, not all adversarial same-session replacements.
It does not eliminate the existing verification-to-execution race. Missing,
detectably tampered, incompatible or revoked signed payloads fall back to a
verified previous runtime or the bundled engine. An interrupted precommit
copy or a published directory without a journal reference cannot become active. A malformed
newest signed record allows fallback from verified prior state and freezes
mutations because the latest committed high-water mark is uncertain.
Ambiguous duplicate generations fail closed to bundled extraction.

The journal guards an intact local store against replay and process
interruption. It uses the existing portable file flush and rename model.
Full container removal, restoration of older app data and sudden filesystem
power-loss durability remain outside that guarantee. The bundled application
floor is the only baseline after store reset. Run newer trust-aware builds
against this store when testing an application downgrade.

## macOS policy and platform gates

The signed copy retains bytes and embedded Mach-O signatures. On macOS it
preserves quarantine on the yt-dlp and Deno entry points, using the enclosing
runtime directory's mark when a copied entry point lacks its own. A failure to
copy quarantine aborts publication. The store grants no Gatekeeper,
notarization, sandbox or library-validation exceptions. A TuneHub signature
authorizes the matching runtime bytes for use by TuneHub. macOS policy still
governs execution.
[Apple Gatekeeper and runtime protection](https://support.apple.com/guide/security/gatekeeper-and-runtime-protection-sec5599b66df/web)

Before distribution, exercise the release-signed and notarized updater path
with a genuinely downloaded, quarantined payload inside the macOS app
sandbox. Verify codesigning and launch behavior on arm64 and Intel, including
universal runtime selection on both. Verify native Linux and Windows x64 and
ARM64 builds, executing their packaged layouts and checking lock, publication,
reopen and rollback semantics on the target filesystems. The Dart target
matrix alone provides format/architecture-policy coverage.

## Verification

| Check | Result |
| --- | --- |
| Core Dart | Scoped analyzer passed. 164 tests passed. |
| Extraction package | Analyzer passed. Ten signed-runtime tests passed on arm64 macOS, including Darwin child execution under the lease and quarantine preservation. |
| Native signed-runtime probe | Compiled an arm64 executable with one temporary key and an empty bundled approval list. OpenSSL 3 signed the inert successor after compilation. The executable installed and ran 2026.02.01, selected it in a new process, rolled back to 2026.01.01, and rejected the same sequence on the next import. |
| App Flutter | Analyzer passed. 172 tests passed and one skipped. |
| Relevant host Python | 17 modular package, 11 runtime preparation and four macOS preparation tests passed. OpenSSL 3 supplied the Ed25519 tool for the modular package tests. |
| macOS release build | A clean `flutter build macos --release --no-pub` produced an arm64/x86_64 universal app. `codesign --verify --deep --strict` passed on the locally ad-hoc-signed clean build. The bundled yt-dlp and both Deno executables passed individual signature verification. Native arm64 version checks reported yt-dlp 2026.12.06 and Deno 2.9.9. |
| Native Linux, Windows and Intel macOS | **NOT RUN**. The available host is Apple Silicon macOS. |
| Developer ID, notarization and quarantined release launch in the app sandbox | **NOT RUN**. This phase used local ad-hoc builds and temporary Ed25519 keys. |

The incremental macOS build succeeded but its outer app signature failed deep
verification at `App.framework`. The isolated clean build passed without
changes to signing settings or entitlements.

## Next downloader phase

Authenticate the bounded approval with the same build policy before trusting
its target, components or manifest digest. Bind delivery to a reviewed,
bounded artifact transfer and a safe extractor that preserves the existing
runtime layout. Carry macOS download quarantine into the prepared source so
the signed install retains it. Pass the tree and detached evidence to
`installSigned` and let the store enforce the sequence, versions, integrity
and lease again at publication. Retry a busy installation without replacing
the active runtime. Keep the production key setup, signed release pipeline,
network transfer, scheduler and Settings integration in their separately
scoped work.
