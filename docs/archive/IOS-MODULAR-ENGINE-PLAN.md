# Phase 2.7.3A — iOS modular engine update architecture

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/IOS-JSC-RUNTIME.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/IOS-MODULAR-ENGINE-PLAN.md).


> Historical design study for the previous QuickJS-based iOS build. Do not
> implement the native runtime assumptions in this document for JSC. See
> [IOS-JSC-RUNTIME.md](../architecture/IOS-JSC-RUNTIME.md). Independent runtime downloads on
> iOS remain disabled; signed application updates only.

**Status** · Architecture and feasibility plan, 2026-12-13. Reviewed
`feature/media-extraction` at `bea0759`. Git reported no staged, unstaged,
or untracked changes at intake. Repository observations and Apple policy below
are verified from source. Lifecycle, file changes and acceptance criteria are
proposals. Open decisions are listed separately.

**Recommendation** · Ship engine changes in signed iOS application updates.
Share the Android payload builder, verification fixtures and Python probe.
If native lifecycle evidence is needed, use a separate, local Xcode test build
with signed fixtures and no release feed. Production independent updates have
no approved iOS channel in this plan.

## Verified current architecture

- [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift) registers
  `dev.tunehub/media_extraction` on Flutter's implicit engine. It accepts one
  extraction at a time, validates the URL argument, rejects cookie files,
  dispatches to a serial native Python queue and returns the JSON report on the
  main thread. The debug smoke channel uses that same queue and can initialize
  Python before the first extraction.
- [TuneHubPython.h](../../app/ios/Runner/TuneHubPython.h) exposes fixed smoke
  functions and `THPythonExtract`.
  [TuneHubPython.m](../../app/ios/Runner/TuneHubPython.m) registers the linked
  `_tunehub_quickjs` built-in, initializes isolated CPython from the bundle's
  `python` directory once using `attempted` and `ready`, disables bytecode
  writes and signal handlers, and releases the GIL between calls. Extraction
  imports `tunehub_embedded_extract` and calls `extract_json` with a Python
  Unicode argument. CPython caches modules in-process. Existing QuickJS
  controls bound resource use. A scene or Flutter engine restart leaves native
  process state intact.
- The [Xcode project](../../app/ios/Runner.xcodeproj/project.pbxproj) targets
  iOS 15.0, links and embeds `Python.xcframework` with Code Sign on Copy and
  runs [Process Python libraries](../../packages/tunehub_ytdlp/scripts/embed_ios_python.sh)
  before framework embedding and final app signing. The preparation scripts
  `prepare_ios_{python,quickjs,ytdlp,ejs}.sh` populate ignored build inputs.
  The embed script uses the upstream Python packaging helper for the selected
  SDK/architecture and extension frameworks, trims the staged stdlib, and
  copies source, metadata, licenses, the adapter and smoke resources into
  bundled site-packages. QuickJS-NG is statically linked into Runner. The
  supported Python slices in the prep script are arm64 device and arm64/x86_64
  simulator.
- The [runtime lock](../../packages/tunehub_ytdlp/lib/runtime.lock.json) pins
  yt-dlp 2026.12.06, EJS 0.9.0, CPython 3.14.10 (iOS support b14), QuickJS-NG
  0.18.0, `embedded-js-v1` and upstream source hashes. The Flutter asset
  supplies the mobile bundled inventory. The shared adapter currently has
  bundled version constants too. iOS has no modular selector or package store.
  Its debug diagnostics may write to the app's temporary directory. Its
  packaged Python home is read-only on device.
- [Engine update providers](../../app/lib/features/media_extraction/application/engine_update_providers.dart)
  expose inventory and release checks through Riverpod. iOS uses the
  signed-application strategy. Upstream stable yt-dlp checks are informational,
  shared and bounded, with opt-in periodic checks while the app is open.
  Android-specific commands and polling already have a dedicated channel
  client. Extraction uses
  [IosYtDlpBackend](../../app/lib/features/media_extraction/data/ios_ytdlp_backend.dart)
  and the existing embedded-backend data contract.

## Verified Android reference and reuse

[Packaging](../architecture/MODULAR-ENGINE-PACKAGING.md) and
[Android lifecycle](../architecture/ANDROID-MODULAR-ENGINE.md) describe the reference. The
review covered the host builder, Kotlin verifier, store and update worker,
durable journal, JNI bridge, shared adapter and the Riverpod integration.

| Component | Reuse decision |
| --- | --- |
| Deterministic payload ZIP and upstream validation | Reuse `modular_engine_archive.py` and its constrained archive profile. Reuse pinned-source verification, version/EJS metadata checks and provenance. |
| Manifest and signatures | Reuse the schema 1 field layout, canonical exact-byte serialization and detached Ed25519 signature. Parameterize the host channel profile only when there is a second consumer. Preserve Android's default output and validator. |
| Android native verifier | `ModularEnginePackage.kt` uses JNI/OpenSSL for Ed25519, pins archive SHA-256 and size, checks local and central headers, validates namespaces and compares retained ZIP bytes to the installed tree. Reuse rules and test vectors. Swift needs its own minimal pre-import verifier and filesystem glue for a fixture loader. |
| Android sequencing and journal | `ModularEngineStore.kt` tracks active, previous, pending, trial, high-water sequence and failure. `DurableEngineJournal.kt` verifies commit/read-back and quarantines uncertain writes. Share transition semantics and fault cases. Keep Android AtomicFile and Kotlin code in place. |
| Android scheduling and transport | `ModularEngineUpdates.kt` uses the fixed standalone release tag, bounded native transfers, an install worker and a serialized commit/cancel decision. Reuse lifecycle semantics. The first iOS experiment needs only a local fixture source. |
| Python adapter | Both platforms package [embedded_extract.py](../../packages/tunehub_ytdlp/ios/embedded_extract.py). Reuse extraction, EJS hashing and the offline probe. Factor the two-package finder and one-shot activation behind an internal helper if iOS needs it. Keep the Android entry point and platform check, and add a narrow iOS entry point to the fixture target. |
| Inventory and Riverpod | Reuse runtime lock and signed-app inventory path unchanged initially. If an iOS fixture UI is needed, inject a narrow status/action client and share status vocabulary and presentation where it fits. Keep Android method names, behavior and tests. Keep native policy authoritative, and leave discovery and desktop outside this change. |

## Verified Apple policy and proposed channel decisions

Apple's Developer Program License Agreement §3.3.1(B) conditionally permits
downloaded interpreted code within its stated purpose, OS security and
storefront limits. §3.3.1(C) also restricts delivery of additional functionality.
App Review guideline 2.5.2 applies a functionality test, and Apple marks it
as applying to App Store and Notarization Review. A yt-dlp/EJS update can
change provider support and extraction behavior even with a fixed bridge.
Treat Python and JavaScript as code in that assessment. The educational
exception does not fit TuneHub. Ed25519 authenticates TuneHub's payload.
Apple's app signing, sandbox and distribution rules still apply.
[Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) ·
[App Review Guidelines §2.5.2](https://developer.apple.com/app-store/review/guidelines/#software-requirements) ·
[Apple platform code signing](https://support.apple.com/guide/security/app-code-signing-process-sec7c917bf14/web)

| Distribution | Verified Apple path | Proposed TuneHub engine policy |
| --- | --- | --- |
| Public and unlisted App Store | Unlisted is App Store delivery and requires App Review. [Unlisted distribution](https://developer.apple.com/support/unlisted-app-distribution) | Signed app update. |
| Custom Apps, including managed installs | Private organizational delivery through Apple Business or Apple School Manager follows approval. [Custom Apps](https://developer.apple.com/support/volume-purchase-and-custom-apps/) | Signed app update through the approved channel. |
| TestFlight, internal and external | App Store Connect beta distribution. Review Guidelines require TestFlight submissions to comply. [App Review Guidelines §2.2](https://developer.apple.com/app-store/review/guidelines/#beta-testing) | Signed TestFlight builds. Exclude fixture support even for internal testers. |
| Xcode Simulator and directly run development-signed device build | Xcode supports local development, with Developer Mode for running on device. [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) | Signed bundle by default. Isolated local fixture experiments only within applicable development terms. Start on Simulator. Review terms before any physical-device fixture experiment. |
| Ad Hoc registered devices | Limited provisioned device distribution under the Developer Program agreement, including §3.3. [Registered device distribution](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices) | Deliver a new signed IPA. |
| Enterprise in-house/MDM | Eligible organizations distribute proprietary internal apps under separate terms. [Enterprise Program](https://developer.apple.com/programs/enterprise/) | Deliver a new enterprise-signed app if eligible. MDM transport gives no engine capability. |
| EU alternative marketplace and qualifying Web Distribution | Apple notarizes alternative apps. Its security guidance restricts executable-code downloads. Web Distribution delivers signed app binaries and updates through Apple submission. [EU distribution](https://developer.apple.com/support/apps-in-the-eu/) · [Web update process](https://developer.apple.com/documentation/marketplacekit/distributing-your-app-from-your-website) | Deliver a new signed, notarized app through the applicable channel. |
| Japan alternative marketplace | Eligible marketplace distribution requires notarized apps and the security criteria include download restrictions. [Japan distribution](https://developer.apple.com/support/app-distribution-in-japan) | Deliver a new signed, notarized app through the marketplace. |

A new region, entitlement or distribution method defaults to signed-app
updates. Any proposal for independent delivery requires review of the exact
channel terms and written Apple confirmation applicable to TuneHub's behavior
before enabling it. A compiled native build policy gates both installation and
startup. Release artifacts omit the fixture channel, key, store, loader and
transfer path. A preference, remote offer, receipt, OS version or locale
cannot enable them.

## Proposed package, manifest and trust

Use the same `engine.zip` bytes where both targets pass compatibility tests.
The allowed contents are `yt_dlp/`, `yt_dlp_ejs/`, its versioned metadata and
fixed license entries. Keep the app's Python home, stdlib, CA roots, QuickJS-NG,
native frameworks, bridge and TuneHub adapter in the signed bundle. Exclude
native libraries, executable modes, bytecode, startup hooks, plugin paths and
installer scripts. No pip or runtime dependency installation.

Use separate `engine-manifest.json` and `engine-manifest.sig` per channel.
Keep schema 1 and its strict keys if the only difference is a new
`ios-development-fixture` channel. That channel implies iOS and uses a
dedicated key and release sequence namespace. The signed envelope carries
`kind`, `schema`, `channel`, `sequence`, exact `components` versions,
`runtime` (Python, QuickJS-NG, bridge protocol), `payload` (filename, size,
SHA-256), and `upstream` (official source URLs and SHA-256 digests). Define
only one channel per envelope. If future compatibility needs a signed minimum
or maximum app build, OS/architecture ranges or additional native-runtime
identity, introduce a new schema for that consumer. For fixtures, explicitly
bind allowed bundle ID/build, SDK and architecture in trusted native build
configuration and test the exact runtime tuple. Android keeps accepting its
current schema and channel.

Verify the detached 64-byte Ed25519 signature over bounded canonical UTF-8
manifest bytes before accepting fields. Enforce the precise canonical form
(sorted keys, compact separators, one LF), strict key sets and types and a
positive sequence below 2^53. Decode and reject ambiguous JSON. Prefer
CryptoKit's raw Curve25519 signing public key and native SHA-256 on iOS.
Convert the pinned SPKI to a raw key on the build host, with cross-verification
against OpenSSL fixtures. Pin keys, channel, compatible tuple, floor and
revoked manifest/archive digests in the signed app. Use ephemeral fixture keys.
For any separately authorized release design, sign only reviewed host-built
artifacts with a protected key. Rotate via signed app updates that add the next
key before use and remove revoked keys later. Offline devices learn new
revocations when they receive that app update.
[CryptoKit signing public key](https://developer.apple.com/documentation/cryptokit/curve25519/signing/publickey)

Match the Android archive bounds initially (16 KiB manifest, 16 MiB ZIP,
4,096 entries, 4 MiB per member, 64 MiB total expansion). Verify payload
length/digest before decoding ZIP members. Validate matching local and central
headers, entry lengths and CRCs, decompression limits, ASCII path namespaces,
case collisions and file-as-parent collisions. Reject links, special files,
traversal, unsafe modes and unlisted files. Use a small profile validator with
an SDK-backed raw DEFLATE primitive if supported by the chosen implementation.
Choose the reader after a fixture spike. Verify component versions and
metadata statically before staging and reverify the retained ZIP against the
full staged tree before activation. Verify EJS vendor hashes through the
trusted offline adapter probe before enabling extraction. TLS, if ever used,
protects transport. The app-pinned signature authorizes the exact payload.

## Proposed lifecycle and storage

**Signed-app path.** Keep the full signed bundle as the permanent fallback.
Inventory shows the installed build and its packaged versions. An upstream
version can indicate that a newer extractor exists. Only a released signed
app build supplies an installable update. Build-host pins, offline smoke and
signed archive checks precede distribution. The platform installs the update.
If a release regresses, ship reviewed known-good engine sources in a newer
signed app build. The signed-app path needs no modular journal or writable
engine directory.

**Fixture path only.** Keep the bundle as Python home. Use a test harness
inbox inside a separate app container. The fixture client may show bundled,
running, pending, previous and approved fixture versions, size, progress
and sanitized failure. Report an available fixture only after signature,
compatibility and sequence checks. A staged fixture has no effect on the
running process. No remote endpoint is needed. A separately authorized
remote design would need a fixed channel feed and asset names, HTTPS with
standard trust, bounded bytes/time/redirects, cancellation before commit and
no network work on extraction or startup.

| Step | Native behavior |
| --- | --- |
| Stage | Use a dedicated `Library/Application Support/TuneHubEngine` root resolved from the sandbox each launch. Store a private same-volume staging directory, journal and manifest-digest package directories there. Use temporary storage only for disposable transfer data. Exclude the managed root from backup, check exclusion after replacement, and apply consistent file protection. Keep it separate from caches, user files, shared containers and Documents. [Apple filesystem guidance](https://developer.apple.com/documentation/foundation/using-the-file-system-effectively) |
| Publish | Stream within bounds and create files exclusively without following links. Sync staged files and directories, atomically rename the complete tree without replacement and sync its parent. Once published, treat the tree as immutable and verify it again before import. Commit pending selection and high-water sequence atomically. Recheck sequence under the writer lock. A new install must exceed the persisted high-water mark and meet the compiled minimum. |
| Select | One native coordinator snapshots recovery/selection once per process before any Python or EJS entry point, including smoke. Use a serial storage owner with a short commit lock and the existing Python queue. Hold a process lease on the selected directory through interpreter lifetime. A Flutter hot restart, scene recreation or background transition cannot switch it. Defer activation to the next fresh process, with no forced exit. |
| Trial and probe | Recheck current policy, signature, archive and published tree. Persist a durable trial before any candidate import, including when starting a previously confirmed modular engine. Permit bundled fallback in the same process only before candidate imports can occur. Load the trusted bundle adapter and install the scoped finder for the two package roots before either can enter `sys.modules`. Preserve isolated home, disable bytecode writes, avoid a writable `sys.path`, and fail closed on mixed/missing origins. Verify CPython, package and linked QuickJS versions, the private hook, EJS series and SHA3-512 hashes. Evaluate packaged EJS lib/core in bounded QuickJS using fixed input. Probe through a controlled offline fixture, with no provider requests, cookies or credentials. |
| Confirm | Atomically clear the trial and record active/previous on successful probe. Expose the candidate to extraction only after durable confirmation. Keep current extraction arguments, response schema and sanitized error mapping. A reported failure after candidate imports begin retires extraction for that process and schedules recovery. Never unload, reinitialize or replace modules in-process. |
| Recover | An unconfirmed trial is abandoned at the next cold start. Try a verified last-known-good local selection other than the failed candidate, or the bundle. Before imports, missing or invalid files, incompatible app upgrades and revoked packages follow the same fallback order. On protected-data unavailability, use the bundle for that process and defer writes and cleanup. A corrupt or uncertain journal selects the bundle and freezes mutation until trustworthy recovery. |
| Roll back | Queue the previous verified package or the bundle for the next process. Reverify the local package against the current app's floor, key set, compatibility and revocations. Rollback never reduces the high-water mark or reaccepts an old install offer. |
| Clean up | After a stable journal commit retain active, previous, pending, trial, any process-pinned package and live stages. Remove orphan digest directories and abandoned stages only inside the managed root. Account for staging plus retained packages when applying a storage cap. Never prune during an uncertain commit or when data is protected. |

Use a versioned, strict journal with `active`, `previous`, `pending`,
`trial`, `sequence` and a sanitized failure code. An explicit bundle
selection differs from absence of pending work. Write a sibling temp record,
flush it, rename on the same volume, sync its parent and verify read-back.
Validate these durability assumptions on supported iOS devices. A rename
without durable journal publication leaves an orphan package. Once any write
outcome is uncertain, suspend cleanup and mutations. Recover only a stable
record consistent with the last verified or attempted commit, preserving any
observed newer high-water mark. Do not infer selection from directory names.
Local sequence protection is scoped to the installation. A reinstall or full
container loss returns to the app's floor. Treat a missing journal alongside
engine data as suspect and fall back without resetting the floor locally.

## Risks and unresolved questions

- **Channel eligibility.** No Apple confirmation exists in this analysis for
  distributing TuneHub's independent updater. Before a device experiment,
  confirm the applicable development terms. Before any distribution proposal,
  confirm the actual channel, geographic eligibility and exact review terms.
- **Signed code still runs in the app process.** A compromised key or bad
  upstream release could run arbitrary Python with the app's access. Archive
  restrictions and the finder protect package layout and imports. They provide
  no isolation against malicious signed Python. Keep release provenance,
  protected signing, explicit review and revocation central to trust.
- **Engine compatibility.** yt-dlp private hooks and EJS contracts can change
  independently of release numbers. Check imports, module origins, EJS hashes
  and bridge behavior before confirmation. The QuickJS deadline bounds JS.
  CPython imports have no safe in-process hard cancellation. Use external
  watchdogs in test runs and conservative interrupted-trial recovery.
- **Filesystem behavior.** Prove file protection, backup exclusion, commit
  ordering and directory sync behavior on supported device OS versions. A
  force quit during the probe is conservatively treated as a failed trial.
  Measure startup time, disk and memory overhead of retained-archive checks.
- **Format scope.** Confirm byte-identical payloads and cross-verifier parity
  using real reviewed pins. Decide whether a future authorized release needs
  richer compatibility constraints. Select the smallest ZIP implementation
  after validating SDK primitives and exact header/DEFLATE behavior.

## Proposed file changes and implementation gates

Only this plan is part of Phase 2.7.3A. Each later phase has its own acceptance
gate. The signed-app path can stop after the first phase.

| Phase | Proposed files and work | Acceptance criteria |
| --- | --- | --- |
| 1. Signed bundle baseline | `packages/tunehub_ytdlp/lib/runtime.lock.json`, `scripts/embed_ios_python.sh`, iOS preparation scripts and `app/ios/RunnerTests/` only where inventory or parity needs tightening. Reuse the existing Settings providers. | Built bundle and native probe report the same locked components across supported slices. Offline extraction initialization and existing response/error contract pass. Inspect production archive and channel behavior for absence of fixture capability. No Android or desktop behavior changes. |
| 2. Shared host package profile | `scripts/modular_engine.py`, `modular_engine_archive.py` if necessary, and `test_modular_engine.py`. Add the fixture envelope and shared positive/negative vectors. | Same inputs produce identical ZIP bytes for both manifests. Android's existing manifest and signature verification contract remains byte-compatible. Cross-channel, wrong tuple, wrong key, altered signature and hostile archives fail. No app-side code runs. |
| 3. Native verification and store | Separate iOS test scheme/target in `Runner.xcodeproj`, proposed `app/ios/Runner/EngineUpdates/` fixture-only Swift policy, verifier and journal, and `RunnerTests/` fault tests. | The native test verifier agrees with golden host vectors and rejects all malformed inputs before import. Fault injection covers short writes, rename, directory sync/read-back, low storage and cancellation. Replay stays rejected after rollback. Orphans cannot be selected, and uncertain state preserves packages. Release archive diff shows the fixture code/key are absent. |
| 4. Local activation and recovery | Fixture target wiring in `AppDelegate.swift`, test-gated hooks in `TuneHubPython.h/.m`, internal helper in `ios/embedded_extract.py`, and a dedicated native restart harness. Add a Riverpod fixture client and Settings state only if needed for the experiment. | Fresh native process loads the expected version/origin, passes offline EJS and confirms before extraction. While extraction runs, stage and rollback requests leave its engine pinned. Kill before/during/after commit and probe, relaunch, and verify fallback and sequence behavior. Failures after import require a new process. Existing Android adapter entry point and iOS extraction channel/results pass regression tests. |
| 5. Distribution decision | Release-policy review and evidence. Any native transfer component, feed, production key or Settings installation action requires separate scope. | Document exact channel permission and supported compatibility matrix before proposing delivery. Until then, signed-app upgrades are the only production path. No feed or release signing is needed to complete phases 1–4. |

## Native test strategy

Use sanitized deterministic fixtures and ephemeral keys. Share host golden
vectors across verifiers. XCTest should cover canonical JSON, manifest
signature/key encoding, archive header disagreement, duplicate/case-collision
paths, link rejection, expansion limits, installed tree tampering, journal
recovery and unavailable protected data. Test FIFO ownership across extraction,
staging, cancellation, rollback and cleanup. Recheck current trust after an app
update with revoked keys or a higher floor, and test that initialized Python
cannot be repointed through either Flutter channel.

On Simulator, terminate and relaunch the fixture app as a native process at
each transition boundary. Include malformed fixture imports, failed probes,
disk exhaustion, background termination and multiple scene registrations.
Exercise the bundle and previous-package fallback with networking disabled.
Use supported simulator slices in CI as available. On a signed arm64 device,
verify bundled initialization, linked extensions, file protection after
reboot/lock and release export isolation. Run fixture-specific device checks
only once development terms permit them. Inspect signed archive resources and
test a signed application upgrade with persistent user data. Preserve the
existing Android packaging and journal tests and run its native standalone
smoke before merging any shared adapter or format change. No live provider
traffic is required for package activation tests.

## Evidence for this plan

This phase reviewed source and official Apple documentation. The plan does
not establish on-device iOS activation or Apple approval for an updater.

- Scoped Dart analysis for the core and extraction package and Flutter
  analysis for the app reported no issues.
- Core Dart suite passed 164 tests. Flutter suite passed 170 tests with one
  skipped. Host Python checks passed 17 package, one adapter and two iOS
  runtime-trimming tests using OpenSSL 3 for the Ed25519 fixtures.
- No iOS build or native smoke run was performed. CoreSimulator was
  inaccessible from the sandbox during device enumeration.
