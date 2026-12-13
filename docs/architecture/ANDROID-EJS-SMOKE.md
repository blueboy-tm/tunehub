# Android EJS smoke (2.6.5)

The Android preparation script verifies and unpacks the same EJS 0.9.0 wheel
as iOS into both ABI-specific runtime ZIPs. Include the wheel metadata and
licenses. Reuse `ios/ejs_smoke.py` and `ios/embedded_extract.py` unchanged
under their existing installed module names. Upstream extractor and solver
sources remain unmodified. Only the runtime transport uses embedded QuickJS;
private upstream hooks are pinned and restored in `finally`.

Run from the repository root:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter analyze --no-pub
flutter run --debug -d emulator-5554 --target=tool/android_python_smoke.dart
```

The debug-only `ejsSmoke` method runs the fixed YouTube Music metadata fixture
three times on the existing serial worker. Require successful JS responses,
zero reported JS/extraction errors, matching versions and video ID, and at
least one usable audio format. Logs contain only sanitized counts, IDs and
bounded diagnostic categories, not signed media URLs or player code. Format
counts can change upstream. TLS verification remains enabled; no remote EJS
components, media download, external JS runtime or FFmpeg is needed for this
smoke. No changes to the production Dart backend in this phase.

The existing 256 MiB QuickJS heap limit, 256 KiB stack limit, 8 MiB input and
4 MiB output limits remain unchanged. The Dart timeout does not cancel an
in-flight native operation. Actual ARM64 execution, process memory peak and
release execution still need device validation. Both ZIPs remain packaged in
split APKs until the optimization phase.
