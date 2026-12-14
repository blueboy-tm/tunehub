# iOS extraction backend (2.5.6 candidate)

> Current iOS development uses the [JSC migration](IOS-JSC-RUNTIME.md).
> Historical native validation below must be repeated for that adapter.

The existing Riverpod backend provider chooses `IosYtDlpBackend` on native iOS.
`MediaExtractor` retains source selection, provider policy, generation and raw
format filtering. Other platform routing is unchanged. The production method
channel exposes only metadata extraction, not arbitrary Python/JS evaluation.
It uses the existing serial worker and pinned CPython, yt-dlp, EJS and QuickJS.
URL arguments are Python Unicode objects rather than interpolated Python code.
The response is bounded to 16 MiB; raw URLs and headers are ephemeral and never
printed by the backend. Debug smoke-channel registration is disabled in release.

Current limitations: explicit cookie files fail closed (no anonymous fallback);
network timeouts and JS limits are bounded, but a 60 s Dart timeout cannot cancel
an in-flight Python extraction. Both native and Dart busy gates prevent another
production extraction while the worker is active. Native production extraction
suppresses the debug raw exception probe. Upstream private QuickJS runtime hooks
are restored after each call and must be checked when updating yt-dlp. No player,
stream playback, service backend or runtime dependency download is added.

Run from app: `flutter test test/media_extraction_test.dart test/ios_ytdlp_backend_test.dart`.
Run `flutter run --no-pub -d <simulator-id> --target=tool/ios_extraction_smoke.dart`.
Expect 3 SC and 3 YM results through the actual backend and shared MediaExtractor,
then IOS_EXTRACTION PASS. Counts may change with provider responses. Real device
release, signing and long-term memory evaluation remain outstanding.
