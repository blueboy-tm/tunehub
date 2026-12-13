# Android CPython preparation (2.6.2b candidate)

Build-host preparation uses the official CPython 3.14.10 Android archives
for x86_64 and arm64-v8a, pinned by SHA-256. The main libraries target API 24.
The downloaded archive cache and prepared runtime are ignored under
`app/android/.generated/`, outside Flutter's `build/` directory. Existing
verified evaluation archives can seed the cache. A checksum failure is fatal.

Run from the repository root on Linux with bash, curl, tar, sha256sum and
Python 3.11 or later:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
```

Each `.generated/python/<abi>/` contains ABI-specific headers, four JNI
libraries (libpython3.14.so and the renamed SSL, crypto and SQLite libraries),
and `assets/python/<abi>/runtime.zip` with the standard library including
lib-dynload, plus its SHA-256. The ZIP avoids Android asset-name filtering
and keeps architecture-specific files separate. Test modules are retained at
this milestone; the test certificates are not a trust store. No runtime
network download is introduced. No Android build configuration is changed yet.

Next: JNI initialization on a serial worker, APK asset extraction to private
storage with version/hash invalidation, verified TLS using a real trust store,
ABI selection, Gradle wiring, and debug/release smoke tests. The archive checks
alone do not establish APK alignment, runtime compatibility or 16 KiB device
support. No 32-bit Android runtime is supplied at this milestone.
