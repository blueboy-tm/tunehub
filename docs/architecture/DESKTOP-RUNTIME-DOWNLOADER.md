# Phase 2.7.4B — Desktop signed runtime downloader

Desktop Settings can check for an approved successor and manually download and
activate it. The app uses the existing [signed runtime trust and store](DESKTOP-SIGNED-RUNTIME.md).
A build configured with a TuneHub desktop release public key can accept
subsequent approvals without an app update. The repository still defaults to
an empty production key set.

## Release assets and signed archive

The source uses a fixed GitHub release tag, `engine-desktop-stable`, in
`blueboy-tm/tunehub`. It requests the following assets directly from the
repository's release download path. GitHub's release asset URL convention
allows a dedicated tag and explicit asset name.
[GitHub release asset documentation](https://docs.github.com/en/rest/releases/assets)

| Asset | Meaning |
| --- | --- |
| `runtime-<target>.json` | Canonical desktop approval with schema 2 |
| `runtime-<target>.sig` | Detached 64-byte Ed25519 signature over the exact JSON bytes |
| `runtime-<target>.tar` | Uncompressed USTAR archive authenticated by the approval |

The approval retains the existing channel, signer, target, runtime protocol,
sequence, component versions, and manifest digest. Schema 2 adds exactly two
signed fields. `archive_bytes` is the exact archive length in bytes, aligned
to a 512-byte block. `archive_sha256` is its lowercase SHA-256 digest. The
filename comes from the validated target. Schema 1 remains available to the
local store import API. The downloader requires schema 2. Revoking an
approval, manifest digest, archive digest, or key blocks the corresponding
offer and subsequent selection under that app's trust policy.

Native Linux and Windows clients request their exact target. macOS also
checks `macos-universal`, whose verified tree must contain both Deno
executables. The signed target must agree with the filename. Candidates are
compared by yt-dlp version and then release sequence. A missing approval on the
original release route means the target has no offer. An invalid signature,
invalid metadata or mismatched asset fails the check. The store verifies the
approval and the current sequence and version floor before Settings shows an
offer. The downloader checks again before it requests the archive, and the
store repeats the checks under its lease at activation.

## Transport and archive validation

Requests use HTTPS and the platform's standard TLS verification. The release
origin is fixed. A request can follow up to two absolute HTTPS redirects to
`release-assets.githubusercontent.com:443` or
`objects.githubusercontent.com:443`. User info and URL fragments are rejected.
The connection timeout is 10 seconds, with a 20-second idle limit. Each
metadata response has a 20-second total limit. The payload has a 10-minute
total transfer limit. HTTP content encoding must be identity. The client
checks declared response lengths when present and counts the actual streamed
bytes. Approval JSON is bounded to 4 KiB and the payload to the signed size
within a 520 MiB ceiling. The UI receives progress and fixed error categories.

The downloader verifies the complete archive digest before extraction. The
USTAR profile requires `manifest.json` first, regular-file entries, valid
header checksums, zero padding and a two-block zero terminator. The parser
uses the authenticated manifest as its file inventory. It rejects unsafe
paths, case aliases, duplicates, file/directory collisions, links, directory
entries, extra or missing files and special archive records. The runtime
tree is limited to the store's 512 MiB file bound and 4,098 payload files.
Using an uncompressed archive makes transfer size and extraction bounds
explicit and adds no runtime library.

The parser preserves the platform's existing tree layout and restores the
executable permissions needed by yt-dlp and Deno on POSIX. It preserves the
bytes of upstream executables, including embedded Mach-O signatures. On
macOS the downloader marks the prepared root as quarantined and the existing
store carries that mark to executable entry points. A failed quarantine
write prevents publication. macOS signing, Gatekeeper, sandbox and notarization
policies still govern execution.
[Apple platform security guidance](https://support.apple.com/guide/security/gatekeeper-and-runtime-protection-sec5599b66df/web)

## Staging and Settings

The download uses a dedicated app-support directory beside the managed
runtime store. A separate download lease guards its temporary directories
across processes. The downloader writes only to a fresh stage and removes
abandoned download stages when it next takes that lease. After authenticating
and extracting the archive, it verifies the full prepared runtime with the
existing manifest verifier. It then passes the tree and the original signed
approval to `DesktopRuntimeStore.installSigned`. The store retains ownership
of immutable publication, active and previous paths, the replay floor,
execution leases and rollback.

Settings shows the upstream yt-dlp release separately from the approved engine
version and download size. A manual install shows streamed progress and
supports cancellation during transfer and preparation. Cancellation closes
the transfer or stops preparation and discards its stage. The final store
transaction runs to completion once started. A busy runtime lease at
publication leaves the fully verified stage available for a manual retry in
the same session. A subsequent retry reuses those files and rechecks trust
and sequence before publication. A busy lease before download defers the
operation and asks the user to retry. Cancelling a deferred install removes
its stage. Staging cleanup is confined to the separate download root.

After activation Settings invalidates the runtime inventory. The existing
rollback action remains available for a managed runtime. Upstream automatic
metadata checks keep their existing behavior. Signed offer checks, downloads
and installations in this phase are initiated by the user.

## Verification

| Check | Result |
| --- | --- |
| Dart core | Scoped analysis passed. 164 tests passed. |
| Extraction package | Scoped analysis passed. All 10 signed-store regression tests passed. |
| Flutter app | Analysis passed. 183 tests passed and one was skipped, including 11 downloader fixture tests. |
| Host Python | 17 modular package, 11 runtime preparation and four macOS preparation tests passed. |
| macOS ARM64 downloader fixture | Passed against a local HTTPS server using a temporary CA, leaf certificate and Ed25519 key. The new downloader installed an inert successor, the existing desktop extraction backend executed it, and rollback restored the bundle. The Settings controller test also verified separate release labels, a permitted redirect, manual activation and refreshed inventory. |
| Clean macOS release build | Built an arm64/x86_64 universal app in an isolated checkout. Deep, strict verification of the local app signature passed with the existing signing configuration. |
| Native Linux, Windows and Intel macOS | **NOT RUN**. The verification host was Apple Silicon macOS. |
| Developer ID and notarized production download inside the app sandbox | **NOT RUN**. Local HTTPS fixtures used temporary keys and inert binaries. |

The fixture suite also checks bad signatures before payload reads, wrong
targets, replay, digest mismatch, truncated and oversized responses,
timeout, cancellation, redirected origins, invalid archive entries, runtime
file mismatch, abandoned stages and a retry after extraction releases its
lease. Failed updates leave the selected runtime in place.

## Remaining for Phase 2.7.4C

Integrate the existing opt-in schedule with signed offer checks and automatic
download and installation. Respect the download worker and extraction lease,
including retry scheduling for busy, transient and interrupted operations.
Continue to separate informational upstream releases from approved TuneHub
offers. Decide whether an automatic session should persist a verified pending
download across app restarts, then validate its cleanup and re-verification
rules. Production key provisioning, signing and published release assets
remain separate. Exercise the signed and notarized production path on macOS,
and verify Windows, Linux and Intel macOS natively before cross-platform
rollout.
