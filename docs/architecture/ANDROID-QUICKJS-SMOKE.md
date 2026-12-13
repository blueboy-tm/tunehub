# Phase 2.6.4a — Android native QuickJS-NG smoke

Prepare the pinned 0.18.0 amalgamation with `prepare_android_quickjs.sh`,
then rerun `build_android_python_bridge.sh`. Both scripts are in
`packages/tunehub_ytdlp/scripts`. The NDK builds PIC static archives for
x86_64 and arm64-v8a at API 24. The existing JNI library links the JS core
with no CLI, libc bindings, OS modules, or runtime dependency downloads.
The existing QuickJS MIT notice is in `packages/tunehub_ytdlp/ios/QUICKJS-LICENSE.txt`
(shared upstream dependency; include applicable notices in distribution).

Run the existing `app/tool/android_python_smoke.dart` target on Android.
Expect `ANDROID_QUICKJS_SMOKE PASS`; the fixed native test covers core JS,
exceptions, interruption of an infinite loop after 100 ms, and recovery.
It uses a fresh runtime, 64 MiB heap and 256 KiB JS stack. The test is
independent of Python and network success. The timer includes the deliberate
interrupt. No arbitrary JS is exposed to Flutter; the debug channel remains
disabled in release. Python-to-JS, EJS and extraction are later milestones.
The 64 MiB smoke cap is not the future EJS heap budget.
