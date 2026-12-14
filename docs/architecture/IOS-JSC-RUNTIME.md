# iOS system JavaScriptCore migration (debug candidate)

This branch replaces the statically linked QuickJS runtime and its built-in
Python module with the public Apple JavaScriptCore C API. Android stays on
Javet/V8 and desktop on Deno. The native iOS minimum remains iOS 15.0.
System JavaScriptCore is supplied by iOS; TuneHub pins its own adapter
version (1.0.0, protocol embedded-jsc-v1), not a fabricated system-engine
version. The signed application inventory probes the fixed adapter and
compares its version with the bundled lock.

The serial Python worker retains isolated CPython, TLS validation, fixed source
policy and the existing metadata-only format selector. The iOS adapter scopes
a separate `jsc` EJS provider to a single request. No upstream source changes,
remote EJS components, plugins, native runtime downloads, browser network APIs
or arbitrary Flutter eval endpoint are introduced. The system framework is
linked, not copied into the app. A fresh JS context group is used per eval;
UTF-8 source and output are capped at 8 MiB and 4 MiB respectively. The AST
clone shim handles plain data, arrays, shared references, RegExp and Date.
It is not a full browser structuredClone implementation.

## Critical release blocker

Public JavaScriptCore C APIs do not provide the previous hard execution deadline,
heap cap or stack cap. The upstream JSContextGroupSetExecutionTimeLimit is
declared in a private header, not used here:
https://github.com/WebKit/WebKit/blob/main/Source/JavaScriptCore/API/JSContextRefPrivate.h

The elapsed-time check rejects late results only after execution returns.
A nonterminating script may block the native worker indefinitely, and native
OOM can terminate the app. The smoke reports hard_deadline=false and
hard_heap_limit=false; do not run infinite-loop tests against this adapter.
The embed script deliberately rejects Profile/Release builds, and the native
eval also fails closed outside DEBUG. Do not remove these gates without a
reviewed public-API resource isolation solution and device evidence.
A WebKit content-process design is a possible future investigation, not an
implemented or verified replacement for the old limits.

## Preparation and validation

On macOS with Xcode and Flutter, from the root:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_python.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ejs.sh
cd app
flutter pub get
flutter run --debug -d DEVICE --target=tool/ios_python_smoke.dart
```

No QuickJS preparation is needed. For an existing worktree use a clean
Flutter/Xcode build so obsolete generated libraries cannot be retained.
The embed script removes the two obsolete staged TuneHub fixtures. The
historical host QuickJS evaluation is not an iOS build dependency.

Verify finite offline smoke, UTF-8/NUL, type/size limits, exception and
fresh-context recovery, AST clone and absence of host APIs. Then compare
real EJS output and latency on the same public media fixtures used for the
prior baseline, and measure physical footprint and release blockers on both
Apple Silicon simulator and a physical device. Debug experiments with live
media can hang; restart the app if needed. Do not interpret Flutter's timeout
as native interruption. iOS store/standalone policy continues to require
signed app updates; no modular installer or independent JS runtime update
is introduced.

This branch has not been built with Xcode or tested on iOS. Prior QuickJS
and Android V8 benchmarks are not evidence of JSC latency or compatibility.
