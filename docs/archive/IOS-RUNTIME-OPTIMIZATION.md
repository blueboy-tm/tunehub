# iOS runtime optimization (2.5.7 candidate)

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/IOS-JSC-RUNTIME.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/IOS-RUNTIME-OPTIMIZATION.md).


> Historical measurements from the previous native engine. The JSC migration
> requires new memory, footprint and latency measurements.

First pass: prune CPython's regression suite (`test`), IDLE, turtle demos and
`ensurepip` from the staged app's stdlib only. The pinned XCFramework/cache,
all other stdlib modules, native extension frameworks, CA certificates,
licenses, yt-dlp, QuickJS and EJS remain unchanged. Applies to all configurations
so the simulator smoke exercises the same trimming as device release. No
runtime installation is supported or needed. No claim of size reduction until
measured on a real Xcode build.

Record a full-engine unsigned device release baseline before applying the
change, then rebuild and compare the same metrics (`du -sk` for the bundle and
`python` directory, plus Flutter's reported size). Allocated disk size differs
from compressed distribution size. Run `python3 packages/tunehub_ytdlp/scripts/test_trim_ios_python.py`,
root Dart checks, Flutter analysis/tests, both iOS smoke targets, and the final
unsigned device release build. Physical-device execution, signing, peak process
memory and longer varied-input stability remain separate verification gates.
