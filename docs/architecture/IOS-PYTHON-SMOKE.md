# Phase 2.5.2 — embedded CPython candidate

> For the current native JS smoke and build instructions see
> [iOS JavaScriptCore runtime](IOS-JSC-RUNTIME.md).

Pinned BeeWare Python Apple Support 3.14-b14: see `prepare_ios_python.sh` for the
release URL and SHA-256. Prepare on the build host before opening/building Runner;
the XCFramework must exist when Xcode plans its build. The prepared directory
under `app/ios/.generated` and download cache are not source files. No downloads
or subprocesses at app runtime. Re-run preparation after changing the lock or
removing the generated directory; avoid concurrent preparation/builds.

Runner links and embeds the XCFramework; the pinned upstream `install_python`
helper copies stdlib and converts extension modules into signed frameworks with
`.fwork` markers. Simulator is ARM64-only for this milestone; physical ARM64
builds use the separate device slice. The no-codesign device test is an unsigned
outer app, not a distributable IPA. For the smoke test use a repo path without
spaces (upstream helper contains unquoted paths).

The fixed smoke method performs three calls to a persistent isolated interpreter
on a serial worker and releases the GIL between calls. No arbitrary evaluation
or access to user input is exposed. This is an exploratory bridge, not the media
extraction backend. The Python runtime is lazily initialized. SSL module loading and CA count are reported. A separate fixed HTTPS request
to www.python.org uses the default SSL context with certificate and hostname
verification required. Network failure does not invalidate the local smoke
test, but the HTTPS gate remains open. No response body is logged. No yt-dlp, EJS, QuickJS, signing bypass or backend changes.

From the repository root:

```
bash packages/tunehub_ytdlp/scripts/prepare_ios_python.sh
cd app
flutter analyze --no-pub
flutter run --no-pub -d <simulator-udid> --target=tool/ios_python_smoke.dart
flutter build ios --release --no-codesign --no-pub
```

Expected: `PYTHON_SMOKE PASS` with `calls` 1, 2, 3 and platform `ios`.
Expect `PYTHON_HTTPS PASS` on a working network; failures report exception types
and optional verification/HTTP codes. Restore the normal Flutter entry point
after the smoke run. Xcode build and
native execution are unverified in the Linux authoring environment. App Store
review, signing/distribution, actual device testing and dependency licensing
remain separate gates.

References: https://github.com/beeware/Python-Apple-support/tree/3.14-b14 and
https://docs.python.org/3.14/using/ios.html
