# Phase 2.6.4b — Android Python to QuickJS

Register `_tunehub_quickjs` before CPython preinitialization using
`PyImport_AppendInittab`. The static QuickJS core is already linked into
`libtunehub_python.so`. No external processes or runtime downloads.

`eval(source: str, timeout_ms: int = 5000) -> str` requires a synchronous
string completion value. Each call owns a fresh runtime/context, with a
256 MiB allocation cap (the iOS EJS-tested budget), 256 KiB JS stack,
8 MiB UTF-8 source and 4 MiB UTF-8 output caps, and a cooperative timeout
of 1–30000 ms. The cap is not a preallocation or a process RSS limit.
Exceptions are mapped to Python exceptions without raw JS error text.
The serial worker holds the GIL during evaluation. No arbitrary eval
method is exposed to Flutter. EJS integration is not part of this phase.

Reuse the existing `ios/quickjs_smoke.py` fixture and upstream license;
regenerate the Python archives, then rebuild the JNI bridge (preparation
replaces the generated Python tree). No QuickJS download is necessary if
the previously generated static libraries are present. Run the existing
`app/tool/android_python_smoke.dart` debug target. Expect
`ANDROID_PYTHON_QUICKJS_SMOKE PASS` covering built-in registration, Unicode
and embedded NUL, exceptions, deadline, recovery, fresh-context isolation,
and limits. The intentional 100 ms loop is not a latency benchmark.
Actual ARM64, release execution and 16 KiB device tests remain pending.
