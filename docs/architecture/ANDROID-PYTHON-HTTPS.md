# Android CPython HTTPS smoke (2.6.2f)

At first process initialization, export active AndroidCAStore system roots to a
private PEM bundle and set SSL_CERT_FILE and SSL_CERT_DIR before initializing
CPython. No trust-all context, test certificates, user-added roots or runtime
network download of CAs. Refresh at each process start; live trust changes and
Android per-domain network security policies are not mirrored by OpenSSL.

The debug-only httpsSmoke endpoint uses a fixed https://www.python.org/ URL,
Python's default SSL context, a 15 s socket timeout and reads one byte. It
requires nonzero CA count, CERT_REQUIRED, hostname checking and HTTP 200.
Failures return exception class names only. The existing native mutex and worker
serialize both smoke methods. No arbitrary URL or code endpoint is exposed.

Rebuild the JNI bridge, then run app/tool/android_python_smoke.dart on Android.
This is a positive TLS smoke, not exhaustive certificate rejection testing.
