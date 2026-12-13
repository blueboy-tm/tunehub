# Android original yt-dlp (2.6.3 candidate)

The Android CPython preparation script now bundles the upstream yt-dlp
2026.12.06 source archive, pinned by the same SHA-256 as iOS, plus its license
and the existing fixed SoundCloud smoke module from `ios/soundcloud_smoke.py`.
The ZIP digest changes, so the existing loader prepares the updated runtime
from APK assets without a network download. Rebuilding preparation replaces
both ABI trees: rebuild the JNI bridge afterward.

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter run --debug -d emulator-5554 --target=tool/android_python_smoke.dart
```

Expect Python, verified HTTPS and three SoundCloud metadata-only results.
The smoke module disables downloads, playlists, remote components, JS runtimes
and FFmpeg use. Only sanitized counts, IDs and timing are returned; direct
stream URLs and headers are not emitted. The method channel is debug-only.
Provider responses and format counts may change. No shared production backend,
QuickJS or EJS is added yet. Device execution, release runtime and performance
must be verified separately; stale extracted runtime cleanup remains pending.
