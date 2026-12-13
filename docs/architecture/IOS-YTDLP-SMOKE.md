# Phase 2.5.3: embedded yt-dlp SoundCloud evaluation

Run `bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh` from the repo root
before building. The pinned upstream source release is SHA-256 checked and its
Python package copied into the app's site-packages at build time. No optional
networking dependencies, JavaScript runtimes or remote components are enabled;
use the standard urllib handler and platform CA store. FFmpeg is not bundled.
The fixed smoke test only retrieves metadata, never media, and logs counts,
format IDs and sanitized diagnostics rather than expiring stream URLs.

Run the existing `app/tool/ios_python_smoke.dart` target on an iOS simulator.
Expect the Python and HTTPS gates to pass, followed by three successful
SoundCloud calls. Format counts are provider-dependent. No playback/backend
integration, YouTube extraction, real-device test or release signing is claimed.
