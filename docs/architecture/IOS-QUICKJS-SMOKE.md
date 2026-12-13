# Phase 2.5.4a — QuickJS-NG native engine evaluation

Run `bash packages/tunehub_ytdlp/scripts/prepare_ios_quickjs.sh` from the
repository root after preparing Python and yt-dlp. It pins the upstream
v0.18.0 amalgamation by SHA-256 and uses Xcode clang to build separate ARM64
static archives for device and simulator (iOS 15 minimum). No CMake, Homebrew,
qjs executable, JIT, or QuickJS OS/stdio modules are needed. Generated files
remain ignored under app/ios/.generated; rebuild after changing the SDK or
cleaning the generated runtime.

Run the existing iOS Python smoke target. The QuickJS smoke test runs on the
serial native worker independently of the network gates. It verifies core JS,
exception reporting, a 100 ms interrupt deadline, and evaluation after an
interrupted script. It uses a fresh runtime with a 64 MiB allocation limit and
256 KiB JS stack limit. No arbitrary JS input is exposed. Expect
`QUICKJS_SMOKE PASS` with version 0.18.0. The elapsed time includes the deliberate
100 ms interruption test; it is not an extraction benchmark.

Python-to-JS integration, EJS, YouTube Music, physical-device execution, and
production cancellation/resource policy remain separate milestones. iOS
compilation and execution must be validated using Xcode; not claimed here.
