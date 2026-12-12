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

Use the appropriate Android SDK/JDK, Xcode or Visual Studio toolchain for other native platforms. Release signing must be configured before distribution. The current interface is intended for development and does not yet implement music playback.

Local application data is stored outside the repository through `path_provider`. Provider settings and Storage & Cache controls are available within the app. Do not commit user data, local signing secrets or generated diagnostic captures.
