# Android embedded V8 runtime

Android replaces its native QuickJS implementation with Javet 6.0.2 (standalone
V8, not Node). The APK pins the runtime; only yt-dlp/EJS interpreted packages
are eligible for the existing signed standalone updater. The current iOS runtime is documented
separately in [IOS-JSC-RUNTIME.md](IOS-JSC-RUNTIME.md); desktop keeps Deno. Unmodified upstream yt-dlp still ships
provider definitions for other engines, but Android enables only its scoped
`v8` provider (or none for SoundCloud).

## Build and test

Minimum Android API is 29 (previously 24); both arm64-v8a
and x86_64 are targeted. From the repository root:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter pub get
flutter run --debug -d DEVICE --target=tool/android_python_smoke.dart
```

Gradle rejects stale generated bridge/protocol markers. The ABI packaging
script checks the V8 library, ELF LOAD alignment and absence of legacy Android
native libraries/fixtures. Verify the actual Javet artifact SHA-256 and
redistribution notices before release; a pinned dependency version alone is
not artifact-integrity evidence. Confirm both ABI split APKs and 16 KiB devices.

The offline smoke requires V8 eval, Unicode, non-string/size rejection,
exception, deadline, fresh-isolate recovery, no host APIs and AST clone checks.
The live EJS smoke requires successful solver output and playable audio, with
no raw script or signed URL logging. Run the signed update fixture harness as
well, including migration from a legacy installed package and anti-replay.

## Boundaries and release gate

The serial native worker passes bounded UTF-8 input/output through JNI.
A fresh V8 runtime is closed per call. The adapter does not bind Java objects,
Node, filesystem or network APIs. The Javet guard applies the existing 1–30000
ms deadline; input is limited to 8 MiB and output to 4 MiB. The V8 heap flag
requests 256 MiB, not a hard process-wide memory or stack cap. Native fatal OOM and stuck operations are now contained by a private
same-UID extraction service; see [ANDROID-EXTRACTION-PROCESS.md](ANDROID-EXTRACTION-PROCESS.md).
Physical arm64 testing was reported for PR #6, including live EJS/playback and separate-process termination/recovery. Repeat native validation on supported targets; x86_64 and 16 KiB device execution remain release gates. A separate process is not a
security sandbox or a hard process-wide memory cap. Do not infer equivalent
sandboxing from the previous QuickJS limit. The structured clone
shim is deliberately limited to the EJS AST data contract; it is not a general
browser structured-clone implementation. Unsupported object/accessor kinds
are rejected. Test representative actual EJS payloads with this version.

The EJS base provider retains upstream vendor version/hash validation.
No remote components, plugins, TLS relaxation or media downloading are enabled.
The explicit format selector avoids FFmpeg-based default-format probing; no
FFmpeg executable is required. FFmpeg internals linked into libmpv and optional
developer fixture tools are a separate matter.

New Android packages use the signed channel android-v8-standalone, release tag
engine-android-v8-standalone, and bridge protocol embedded-v8-v1. Existing
signature, archive verification, rollback, and sequence floor are preserved.
The legacy feed is not overwritten. Neither the PR nor its offline CI
authorizes signing or release.

## Prior lab evidence (historical experiment, not current build)

Four sequential A/B runs produced identical output on the same device.
Mean QuickJS evaluation was 9.371 s; mean V8 init + eval 1.791 s.
Six V8-only calls succeeded; four non-overlapping resolves averaged 7.079 s
and first-ready averaged 7.468 s. The lab used a different provider transport
and a JSON clone shim, so repeat native/output/performance tests on this branch.
