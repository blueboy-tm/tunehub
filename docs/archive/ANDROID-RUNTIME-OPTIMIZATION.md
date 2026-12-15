# Android stdlib trim (2.6.7e)

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/ANDROID-V8-RUNTIME.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/ANDROID-RUNTIME-OPTIMIZATION.md).


> Historical pre-V8 baseline. The native Android runtime is now V8; see
> [Android V8 runtime](../architecture/ANDROID-V8-RUNTIME.md). The old QuickJS-specific
> profiling controls are retired and the measurements are not V8 measurements.

The default build-host runtime ZIP excludes only the top-level CPython
`test`, `idlelib`, `turtledemo` and `ensurepip` directories, matching the
conservative iOS policy. All other stdlib files, native extensions, ABI-specific
sysconfig files, bundled yt-dlp/EJS, smoke modules and included licenses remain.
The source prefix and pinned archives are unchanged. No runtime downloads,
TLS changes or QuickJS limit changes. `TUNEHUB_ANDROID_PYTHON_TRIM=0` restores
full stdlib packaging for comparison/diagnosis; rebuild the JNI bridge after
preparation because it replaces the generated Python directory.

Pre-trim single-ABI release APK baseline: arm64-v8a 53,650,900 bytes;
x86_64 55,289,674 bytes. This baseline includes the optional QuickJS heap
probe build. Keep the same probe mode and build configuration for comparison.
Run the offline packer test, prepare both ABIs, rebuild JNI, rebuild the slim
APKs and check ZIP alignment. Compare runtime ZIP size/file count, APK bytes,
and cached/uncached startup. Repeat Python/HTTPS/QuickJS and extraction smoke
checks; repeat the stability benchmark later if service availability allows.
Native extension trimming, release execution, ARM64 hardware and 16 KiB
runtime verification remain separate gates. No size or performance gain is
claimed until measured on the real Android build.

## Measured results (2026-12-13)

Validation host: Android 14 / API 34 x86_64 emulator, 4 KiB page size.
Pinned runtime: CPython 3.14.10, yt-dlp 2026.12.06, QuickJS-NG 0.18.0,
EJS 0.9.0. Both ABIs build; runtime execution was tested on x86_64 only.

| Metric | Before trim | After trim (probe on) | Final APK (probe off) |
| --- | ---: | ---: | ---: |
| arm64-v8a APK bytes | 53,650,900 | 43,763,796 | 43,759,036 |
| x86_64 APK bytes | 55,289,674 | 45,403,230 | 45,395,214 |
| Runtime unpack/publish (cache miss, ms) | 2,837 | 1,333 | Not measured |
| Loader + Python init + first smoke work (ms) | 3,998.9 | 2,498.9 | Not measured |

Trim excludes 1,849 files / 37,934,198 uncompressed bytes per ABI.
Final runtime ZIPs: arm64-v8a 8,626,032 bytes, x86_64 8,714,276 bytes.
The two final single-ABI builds passed the packaging and runtime digest checks.
ZIP alignment at 16 KiB passed on the probe-enabled trimmed APKs; final APK
alignment should be checked again. Both final JNI bridges report 0x4000 LOAD
alignment. These are static checks, not proof of 16 KiB runtime compatibility.

Release extraction smoke on x86_64 passed all six calls: SoundCloud 3/3
(7,180 / 4,531 / 4,483 ms) and YouTube Music 3/3
(10,473 / 9,475 / 12,113 ms). Raw/filtered/audio counts: SC 2/2/2;
YM 44/41/7. This is a separate smoke-target APK, not the full-app APK above.
Core Dart and Flutter test suites passed per the developer's local report;
Flutter analyze reported no issues. Offline packer test passed.

The pre-trim debug benchmark passed 15/15 extractions (SC 5/5, YM 10/10).
The post-trim debug benchmark stopped on YM #6 with bot_confirmation
before QuickJS ran (SC 1/1, YM 5/6 attempted). Do not treat the incomplete
run as a full regression pass or retry automatically. QuickJS peak tracked
heap was 179,982,213 bytes for all five successful post-trim YM calls;
limit 268,435,456 bytes. Process peak RSS was 691.80 MiB before trim and
702.11 MiB in the incomplete post-trim debug benchmark; these are not
release memory measurements or evidence of absence of leaks.

Remaining validation: real arm64 hardware, actual 16 KiB runtime, and a
complete post-trim stability run when service availability permits.
The final builds have heap probe disabled; their full-app runtime execution
has not been separately demonstrated by the smoke-target result.
