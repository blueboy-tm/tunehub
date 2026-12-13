# Extraction failure contract

The desktop and embedded mobile adapters return stable, sanitized failure codes
through ExtractionException. Presentation may localize by code or use the safe
English message getter. The existing desktop CLI prints both code and message.
There is no extraction result page or player in this scope.

Recognized upstream failures include human verification, authentication, age and
regional restrictions, rate limits, private/member media, unavailable media,
HTTP access/server failures, TLS, network and JavaScript errors, and missing
formats. Classification is best-effort; unknown errors remain engine_failed.
No upstream exception text, signed URL, cookie or header enters the public
failure payload. Android debug diagnostics remain opt-in. No new retries,
authentication flow, or access-control bypass is added.

Offline tests:
- python3 packages/tunehub_ytdlp/scripts/test_embedded_extract_errors.py
- cd app && flutter test test/media_extraction_test.dart test/android_ytdlp_backend_test.dart test/ios_ytdlp_backend_test.dart

Mobile builds must regenerate their embedded Python assets after this change.
Host Flutter analysis/tests and actual mobile Release verification remain required.
