# Android extraction process isolation

Integrated in Goal 5 via PR #6 and PR #11. Physical arm64 tests reported distinct PIDs, watchdog/IPC recovery and signed reload during existing playback. This does not establish x86_64 or 16 KiB device execution. Keep the following native checks for future changes and release candidates.

## Ownership and lifecycle

Runner MainActivity and Flutter remain in the normal application process.
The manifest declares one non-exported bound service, `:extraction`, with the
same application UID, signing identity, permissions and app-private storage.
It is not an isolated UID or a security sandbox. Only this service initializes
CPython, V8, the bundled runtime home, native package verifier, engine store,
download worker and durable update journal. The runtime loader and store reject
calls outside the expected process. No new native runtime or download policy
is introduced. Playback and UI remain in the original process.

An application-context binding survives Activity and FlutterEngine recreation.
At service startup the store opens and captures its selection before update
commands can stage a package. Existing signed verification, activation trial,
anti-replay sequence, cancellation and rollback semantics are retained.
After a successful signed install, rollback or restore, the client drains
previously sent IPC work and requests retirement. The service checks that
startup is finished, no work is admitted, and the durable change is pending.
It exits only its own PID; the client binds a fresh worker after Binder death.
New extraction requests are held unsent within their original
deadline while the new worker verifies and probes the selected engine. A single
bounded recovery is allowed after failed imports or death during activation.
Status/cancel during committed reload do not enqueue competing work. If drain
or activation fails, the real journal state is retained; no update mutation is
replayed. A later automatic cycle or manual Reload action can resume a pending
change. Worker crash or OS reclamation may also activate a pending engine.
A failed candidate import still retires its interpreter, and a durable trial
left by a killed worker is recovered on the next service process.

The service is not a started or foreground service. On loss of its last
binding it retires its process; no independent lifetime or background update
delivery is promised. A new request after worker death binds a fresh service.
In-flight sent requests fail instead of being silently replayed. A lost update
response is not proof that publication failed: query status after reconnect
before repeating a mutation. No journal is cleared to recover.

## IPC and resource boundaries

The existing Flutter channels and error contract are retained. A private
Messenger accepts only fixed command names and the existing URL input;
the Binder transaction carries a small Bundle and one write descriptor.
Same-UID sender, debug smoke and isolated test-APK fixture gates are checked.
A length-prefixed pipe transfers a UTF-8 reply (16 MiB maximum; status maps
64 KiB; fixed error codes 64 bytes). No media URL, token, cookie, JS source
or extraction payload is written to a temporary response file or logged.
The main process reads on a bounded reader pool; the main thread delivers
channel completion. Duplicate native requests are rejected, and at most 12
IPC requests are admitted. Explicit cookie import remains unsupported.
The existing Python adapter validates allowed HTTPS sources.

Native operations, including initial store/runtime preparation, have an
independent 50-second watchdog in the extraction process, armed at admission.
The existing V8 guard (up to 30 seconds per evaluation), heap configuration
and JS input/output caps remain unchanged. If the outer native deadline
expires, the watchdog kills only its own PID, rather than trying to interrupt
and reuse CPython. The UI sees a sanitized failure on pipe EOF or binder
disconnect; its fallback native IPC deadline is 57 seconds, before the
existing Dart 60-second deadline. A timeout or pipe failure must not replay a
provider request. A watchdog termination can interrupt concurrent downloads;
the existing durable journal/staging cleanup handles interrupted writes.

This is failure containment, not a hard total-memory budget. Android can
still reclaim either process under device-wide pressure; a broken kernel,
same-UID attacker or platform-level crash policy is outside the guarantee.
A native crash can also stop the worker before it returns a complete frame.
Do not claim a proven device OOM guarantee or lower total RSS. Measure both
PIDs (prefer summed PSS for shared pages), startup overhead and playback
latency with the final APK.

## Required verification

From a fresh worktree of the revision being tested (no QuickJS preparation):

```sh
bash packages/tunehub_ytdlp/scripts/prepare_android_python.sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
cd app
flutter pub get
flutter run --debug -d DEVICE --target=tool/android_python_smoke.dart
```

The smoke checks distinct UI/worker PIDs and a synthetic 2 MiB pipe reply
before the existing Python, HTTPS, SoundCloud, V8 timeout/recovery and EJS
checks. No production method accepts arbitrary JS, filenames or process IDs.
The test-only signed-engine APK additionally terminates its own worker and
asserts that the original UI PID survives and the next probe uses a different
worker PID. A fixed test-only 60-second stall verifies the actual 50-second
watchdog without executing arbitrary JavaScript or intentionally exhausting
memory. Its signed crash-on-import fixture must recover the durable trial
without losing the UI. Run the existing emulator lifecycle harness from
[ANDROID-MODULAR-ENGINE.md](ANDROID-MODULAR-ENGINE.md).

Host unit tests: from app/android, with prepared assets, run
`./gradlew :app:testDebugUnitTest --tests 'dev.tunehub.app.ExtractionIpcTest' --tests 'dev.tunehub.app.DurableEngineJournalTest' -Ptarget-platform=android-arm64`.
They cover framing, Unicode, large replies, malformed lengths, truncation and
journal recovery. The offline Python CI includes source-wiring checks; this is
not a substitute for compilation or Android IPC execution.

Run the signed fixture with automatic reload during a native operation and verify
the old call completes, new worker PID differs, and UI PID stays unchanged.
The overall reload deadline is 120 seconds; a queued extraction still has its
original 57-second native client deadline. Do not advertise guaranteed seamless
next-track switching while activation is underway. Current audio playback is
independent of this worker.

For full release validation, run the native smoke on arm64 and x86_64; verify signed update
activation/rollback, crash recovery, concurrent cancellation/status,
Activity recreation, service watchdog expiry, large/invalid replies,
three-provider playback and 16 KiB device execution. Keep the PR draft until
those pass. Prior V8 playback timings and ABI checks preceded this process
change and must not be claimed as evidence for it. No actual device/native
build of this isolation revision was performed in the editing environment.
