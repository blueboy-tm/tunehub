# Android extraction backend (2.6.6)

> Current Android native execution is hosted by the private extraction service.
> See [ANDROID-EXTRACTION-PROCESS.md](ANDROID-EXTRACTION-PROCESS.md) for IPC,
> process lifetime, watchdog and release validation. The original extraction
> policy and provider contracts below remain applicable.

The Android production channel `dev.tunehub/media_extraction` uses the same
Dart protocol and embedded Python adapter as iOS. The platform provider selects
Android lazily. The debug-only smoke channel remains gated by FLAG_DEBUGGABLE.
Python receives a UTF-16 decoded URL, not arbitrary source; the shared adapter
checks HTTPS/provider hosts and rejects playlists. Explicit cookie files are
unsupported. No signed URLs or raw engine exception messages are logged.

The process-wide serial worker and atomic extraction gate reject overlapping
production requests, including across Activity recreation. The Dart timeout
(60 s) does not cancel Python: the local and native gates remain busy until
completion. The response is bounded to 16 MiB and uses ASCII JSON. Existing
TLS trust, pinned EJS transport, and offline dependency packaging are unchanged.

Run from the root:

```sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter analyze --no-pub
flutter test test/ios_ytdlp_backend_test.dart test/android_ytdlp_backend_test.dart
flutter run --debug -d emulator-5554 --target=tool/android_extraction_smoke.dart
```

Then exit and run the same smoke target in release mode on the x86_64 emulator.
It reports sanitized counts for three SC and three YM requests via the real
provider and MediaExtractor. No new runtime ZIP is required. Physical ARM64,
16 KiB runtime execution, peak memory and size optimization remain open.
