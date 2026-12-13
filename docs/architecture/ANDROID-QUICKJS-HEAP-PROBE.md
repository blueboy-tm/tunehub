# Phase 2.6.7b — QuickJS accounted heap profiling

Opt-in build-host instrumentation of the pinned QuickJS-NG 0.18.0 amalgam.
The archive hash is checked before patching a temporary copy. Record the
maximum `malloc_size` after successful calloc/malloc/realloc in the default
allocator, resetting before each Python eval (including runtime creation).
This measures QuickJS allocator accounting, not total native RAM, process
RSS, actual arena mappings, or Python allocations. Peak during a transient
realloc is not necessarily represented. No limits, extraction options or
upstream extractor logic change. Only numeric measurements are logged,
and only for debug extraction requests. The probe adds small overhead.

From the repo root:

```sh
TUNEHUB_QJS_HEAP_PROBE=1 bash packages/tunehub_ytdlp/scripts/prepare_android_quickjs.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
```

Run `app/tool/android_extraction_benchmark.dart` in a fresh debug process.
Collect `adb logcat -d -s TuneHubQJS:I` and the benchmark summary. Compare
`peak_heap_bytes` with the 256 MiB limit and process RSS separately. Do not
infer leak absence or lower a heap limit from a single fixed player fixture.
A missing report is not a zero measurement (early failures may skip logging).

Restore the normal library before release or further timing comparisons:

```sh
TUNEHUB_QJS_HEAP_PROBE=0 bash packages/tunehub_ytdlp/scripts/prepare_android_quickjs.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
```

No Python runtime ZIP regeneration is needed. The mode marker follows the
static library and controls JNI compilation. ARM64 and actual 16 KiB device
execution remain to be verified separately.
