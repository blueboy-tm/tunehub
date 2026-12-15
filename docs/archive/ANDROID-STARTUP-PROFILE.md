# Android startup profiling

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/ANDROID-V8-RUNTIME.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/ANDROID-STARTUP-PROFILE.md).


Debug-only timing, with no external requests in `tool/android_startup_profile.dart`.
Run on a fresh process, not hot restart. Preserve the extracted runtime for the
first run (cache hit). The loader emits a cache-hit/miss marker; on miss it
separately reports asset copy/hash verification and unpack/publish. Loader total
includes preparation, system trust (including TMPDIR) and loading native code.
Native timing includes the one-time CPython initialization, then the offline
smoke operation (imports, hashing, compression, SQLite and response). Dart's
end-to-end timing includes dispatch, loader, native execution and response.
Totals overlap constituent phases; do not add both. No path or sensitive data
is printed. The existing debug smoke channel is not registered in Release;
production extraction logs initialization timing only when diagnostics is enabled.

For a clean cache-miss test on a debuggable build, stop the app and delete only
`no_backup/tunehub-python` with `adb shell run-as dev.tunehub.app rm -rf
no_backup/tunehub-python`. Do not use pm clear: that would remove user data.
The next call will unpack the same bundled runtime, without downloading anything.
Repeat from a fresh process to observe a cache hit. Keep heap-probe mode and
other build settings the same between runs. Measurements are Debug emulator
observations, not device or Release performance guarantees.
