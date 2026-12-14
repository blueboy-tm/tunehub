# Android standalone automatic engine updates

Eligible standalone builds with a working native trust configuration default to
automatic maintenance only when no preference has been saved. Existing choices
and intervals are unchanged. Store builds continue informational checks only.
The existing in-session scheduler checks signed offers and downloads and stages
a compatible package through the native updater. After durable publication the native client automatically drains previously dispatched
work, retires the idle extraction service, and waits for a fresh Binder and
cold-start verification/probe. The main app/player is not restarted and live
Python imports are never replaced. A later automatic cycle resumes a pending
activation using the reload command without repeating check/install. Store builds
cannot use reload. Manual install, rollback and restore share this path.

One initial attempt and up to three retries use the desktop delay policy
(5 seconds, 30 seconds, 2 minutes). Only explicitly classified transient network
failures and busy operations retry. Signature, integrity, TLS, incompatibility,
rate limits and other permanent failures end the cycle. Turning automatic updates
off interrupts automatic work, but not manual work. Manual cancellation and
restore/rollback stop queued automatic work; a publication already committed
remains subject to the existing native journal and idle reload rules. A native
cancellation epoch also rejects check/install actions cancelled before the serial
worker starts. No signature, archive, sequence or compatibility rules are relaxed.

## Reload validation (current candidate)

The automatic reload implementation is pending native compilation and emulator/device
validation. The lifecycle fixture now checks a signed install while a native call
is outstanding, worker PID replacement with the same UI PID, automatic rollback,
restore and fallback after a failed candidate import. Host-only historical results
below predate process isolation and automatic reload.

## Historical verification

Patch prepared against `a032979`. Focused mocked-channel tests and existing native
fixture harness are intended for Linux/Android verification. Actual analyzer,
test, build and emulator results must be recorded after execution. Production
keys and release assets remain unconfigured. No device or production feed has
been verified by the patch author.

## Linux verification results

- Dart and Flutter analysis: PASS.
- Flutter regression suite: 191 passed, 6 skipped.
- Android automatic update and bridge tests: 10 passed.
- Kotlin compilation and journal unit test task: PASS.
- Android x86_64 debug test APK build: PASS.
- Native emulator lifecycle harness: PASS.
- Signature rejection, cancellation, activation, anti-replay,
  rollback, crash recovery and bundled fallback: PASS.
- Production HTTPS automatic update and physical ARM64:
  NOT RUN.
