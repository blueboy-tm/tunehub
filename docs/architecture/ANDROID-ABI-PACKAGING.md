# Android ABI-specific Python packaging

Flutter's ABI splits filter native libraries but ordinary assets are shared.
The original release APKs contained both Python runtime ZIPs. Generated JNI and
asset sources now select the ABI(s) specified by Flutter's `target-platform`
property. A normal debug run selects its target device's runtime. The generated
source Sync tasks remove stale outputs when the target list changes.

For slim standalone release APKs, from the repository root run
`bash packages/tunehub_ytdlp/scripts/build_android_split_apks.sh` after preparing
Python and the JNI bridge. Gradle resolves the pinned V8/Javet library. The script builds two separate single-target
split APKs and copies the checked outputs to `app/build/tunehub-abi-apks/`.
It verifies the exact two Python asset entries, the selected native ABI, five
required Python shared libraries, the pinned V8 ELF and its 16 KiB LOAD alignment,
runtime SHA-256 and APK ZIP integrity. It uses the
existing Flutter build signing configuration; it does not sign or publish anew.
Use Android SDK `zipalign -c -P 16 4` separately to check APK alignment.

A multi-target build still intentionally includes both runtime assets; standard
multi-target `--split-per-abi` does not make those assets ABI-specific. This
change does not optimize Android App Bundles or Play delivery. No runtime
layout, Python contents, TLS policy, or runtime download behavior changes.
Native compilation and both ABI device tests are required separately. The build script
uses Python 3.11+ on the build host for `hashlib.file_digest`.
