# Android extraction stability benchmark (2.6.7a)

Run the existing production extraction backend in a separate development-only
Flutter entrypoint. No native changes, downloads of runtime dependencies, or
changes to extraction policy are needed. The entrypoint is not the normal app.

```sh
cd app
flutter run --debug -d emulator-5554 --target=tool/android_extraction_benchmark.dart
```

Use a fresh app process (stop any previous `flutter run` first); do not hot
restart the benchmark. Existing extracted runtime files may be reused. Record
whether this is a first install or a cached-runtime launch. The test runs one
SoundCloud extraction, ten YouTube Music extractions, then four SoundCloud
extractions. It uses a single backend and extractor, serial calls, and a
three-second gap between calls. It stops on the first failure, with no extra
benchmark retry, to avoid repeatedly hitting a potentially failing service.
The engine's existing retry policy is unchanged. Do not rerun repeatedly if
rate limited. Only sanitized error codes and metrics are printed.

`ProcessInfo.currentRss` and `ProcessInfo.maxRss` return byte counts for the
whole process (including native code). The reported values are MiB. The peak
is a process-lifetime high-water mark, not an isolated per-extraction peak.
RSS includes shared mappings, is not PSS or private heap size, and cannot
separately attribute memory to Dart, CPython or QuickJS. Endpoint and ten-second
idle RSS can indicate retained memory but do not prove a leak or its absence.
No forced garbage collection is used. Baseline is before the first extraction,
so the final delta includes legitimate lazy runtime initialization. The first
SoundCloud duration includes that startup; the separate warm median excludes it.

A PASS requires 5 successful SC and 10 successful YM calls with the expected
media IDs, at least one non-DRM audio format, no JavaScript runtime warning,
and available memory measurements. No exact format count is required since
provider responses can change. No raw metadata, signed URL, or header is logged.
A failure is reported with partial counts and available memory measurements.
A final SC success also checks continued usability after the YM workload.

This is a debug emulator baseline, not a real-device or release performance
claim. For a later like-for-like release run, use `--release` on a supported
physical Android device (the Flutter x86_64 emulator release mode may not be
supported). Compare identical fixtures, build modes, ABI, and network conditions.
