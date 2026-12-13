# Phase 2.5.4b — Python to QuickJS

Register `_tunehub_quickjs` via `PyImport_AppendInittab` before CPython
initializes. The built-in is linked into Runner; no Python extension wheel,
external executable, OS bindings, or new runtime downloads are required.

`eval(source: str, timeout_ms: int = 5000) -> str` runs synchronous global
JavaScript and requires a string completion value. Use `JSON.stringify` for
structured results. Each evaluation creates and frees its own runtime and
context, with a 64 MiB allocation limit, 256 KiB JS stack limit, 8 MiB UTF-8
input and 4 MiB UTF-8 output limits, and a cooperative deadline of 1–30000 ms.
Timeout, evaluation, and contract failures become Python exceptions. No raw
JS error text is logged. The GIL is held during evaluation on the existing
serial worker; the Flutter UI thread is not used. This is not a general
Flutter eval channel. Async jobs, module loading, end-to-end cancellation,
and EJS compatibility are not established by this test.

Run the existing `tool/ios_python_smoke.dart` target after applying this
patch to the corrected 2.5.4a baseline. Expect `PYTHON_QUICKJS_SMOKE PASS`
with Unicode, embedded NUL, exception, timeout, recovery, isolation and
contract checks. The intentional 100 ms loop is not a performance benchmark.
No new prepare scripts are required if the existing generated libraries
are present. Xcode/iOS execution and unsigned device build remain to be
validated. EJS and YouTube Music integration are separate milestones.
