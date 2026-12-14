# TuneHub app

Native Flutter discovery client backed by the local `tunehub_core` Dart package.

```sh
# From app/
flutter pub get
flutter analyze
flutter run -d linux
flutter build linux --release
flutter build apk --debug
```

Use the appropriate Android SDK/JDK, Xcode or Visual Studio toolchain for other native platforms. Release signing must be configured before distribution.

TuneHub plays one track at a time in the foreground. Tap the Mini Player to open Now Playing for artwork, progress, seeking and volume. Playback continues while browsing the app. At the end of the track, Replay starts the same track on request. Volume is retained for the app session. Seeking is available when the stream reports a duration and supports seeking. Linux playback requires libmpv.

Now Playing lists eligible audio qualities and offers video and resolution selection on supported YouTube and YouTube Music recordings. Audio is the default. Quality changes use the current extraction until the selected rendition needs fresh URLs. TuneHub supports combined video streams and direct video with a separate direct audio stream. DRM and fragment-only streams remain ineligible. Building Linux video support requires the libmpv and libepoxy development libraries.

Run the Linux quality and video smoke test with `flutter test -d linux integration_test/playback_quality_native_smoke_test.dart`. It generates short local fixtures with FFmpeg and libx264. Pass `--dart-define=PLAYBACK_YTDLP_RUNTIME=/absolute/path/to/runtime` to include the live public YouTube check using an installed TuneHub extraction runtime.

Local application data is stored outside the repository through `path_provider`. Provider settings and Storage & Cache controls are available within the app. Do not commit user data, local signing secrets or generated diagnostic captures.
