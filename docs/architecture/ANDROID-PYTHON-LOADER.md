# Android Python loader (2.6.2d/e candidate)

Prepare and compile the pinned runtime on the Linux build host before building:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter run --debug -d emulator-5554 --target=tool/android_python_smoke.dart
```

Gradle generated source directories package the four CPython libraries and JNI
bridge per ABI and both ABI-specific ZIP assets. Only the installed process ABI
is unpacked. This initial packaging duplicates the compressed stdlib in split
APKs; optimizing that is deferred until extraction works. Build inputs remain
outside Git and survive Flutter clean. Missing inputs fail the build; no
network download is performed by the app. Android minSdk is at least 24.
For APK builds use `flutter build apk --release --split-per-abi
--target-platform android-arm64,android-x64` (one line). 32-bit builds are
intentionally rejected. Do not pass --no-pub for release on the tested Flutter.

The process-lifetime serial worker prepares a SHA-256 checked ZIP in private
no-backup storage and publishes the directory by rename after complete extraction.
A matching marker and encodings file permit reuse on later launches. Old
runtime directories are not yet pruned. The archive path and size are bounded.
The first call includes unpacking; warm calls reuse the interpreter. The debug
channel is registered only for debuggable apps and exposes only the fixed smoke
method. No production extraction endpoint is enabled. TLS trust setup, actual
APK alignment, release execution and physical-device tests remain pending.
