# iOS EJS evaluation (2.5.5)

Prepare `prepare_ios_ejs.sh` before building. The pinned EJS 0.9.0 wheel is
bundled alongside unmodified yt-dlp 2026.12.06 and embedded QuickJS-NG 0.18.0.
The smoke test adapts only QuickJS runtime discovery and its console/stdio
transport for the duration of a serialized extraction. Upstream EJS version
and hash checks are untouched. No runtime dependency download, media download,
external JS executable, FFmpeg, cookies, or credentials are configured.

Run `flutter run --no-pub -d <simulator-id> --target=tool/ios_python_smoke.dart`
from app. Three successful extractions with nonempty audio formats and actual
successful EJS responses are required for PASS. Network changes, unsupported
formats, and runtime memory/stack limits can cause failure. Logs omit stream
URLs, headers and raw provider messages. This is not the production backend.
The two private yt-dlp interfaces must be checked whenever the pin changes.
