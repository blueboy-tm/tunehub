# iOS system JavaScriptCore via WebKit worker (current development runtime)

The first JSC experiment used the public JavaScriptCore C API directly in the
application process. Its Apple Silicon simulator extraction and offline smoke
passed, but elapsed-time rejection did not stop a running evaluation. This
revision replaces that transport with public WebKit APIs on iOS 15+.
Android remains Javet/V8 and desktop remains Deno. The internal Python eval
contract and adapter version (1.0.0, not the OS JSC version) remain unchanged
in the integrated development runtime; the builtin reports transport=webkit_worker
and inventory checks the actual transport and a finite evaluation.

## Boundaries

The existing serialized CPython worker still owns yt-dlp/EJS, network requests,
TLS validation and source policy. It never evaluates JavaScript in the app
process. Each eval uses a fresh offscreen WKWebView with an ephemeral data
store and a fresh blob DedicatedWorker. The fixed local page is loaded via
loadSimulatedRequest:response:responseData: from a constant synthetic origin;
the request is not sent to that URL. The page receives the script as a
structured argument to callAsyncJavaScript, not interpolated HTML or an
arbitrary Flutter eval endpoint. It posts the source to the worker and never
evaluates it on the page thread. The worker uses system JSC and an AST clone
fallback on older OS versions. It must return a string.

The simulated response sets CSP default-src 'none', connect-src 'none',
script-src 'unsafe-eval' (needed only for local eval), worker-src blob: and
other explicit denials. Compiled content rules block HTTP(S), WS(S), FTP and
file loads, except the exact simulated main document. The navigation delegate
allows only that initial document. There are no script message handlers,
host objects or cookie imports. Worker ambient browser network, storage,
nested-worker and messaging entry points are hidden before evaluation.
This is defense in depth, NOT proof of a completely capability-free sandbox:
WebKit APIs and CSP behavior vary across OS releases. Verify network denial
with instrumented native tests on each supported OS, including prototype
access and dynamic imports. No media/provider URL or raw script/result is
logged or stored in a response file. The compiled static content rules may
be cached by WebKit; they contain no user data.

UTF-8 input is limited to 8 MiB and output to 4 MiB, checked in the worker,
page and native bridge. These are protocol bounds, not heap caps; a script
could allocate before any check. The page timer calls Worker.terminate()
and revokes its blob URL before returning a fixed timeout code. The native
Python worker independently waits on a semaphore only until the original
1..30000 ms budget, with a 500 ms margin reserved by the page. Native wait
releases the GIL and never blocks the UI thread. A page-reported timeout
allows a new worker on the next call. A host wait expiry quarantines JS
evaluation for the rest of the app session and schedules view cleanup;
no retry storm or direct in-process JSC fallback. Late callbacks cannot
publish a result twice. Content-process termination is a sanitized error,
and a later eval may create a new view. The existing serialized Python
worker and no-cookie policy remain.

## Resource and public-release limits

Worker.terminate is a public Web API, and WKNavigationDelegate provides a
content-process termination notification. Neither gives the application a
public deterministic kill API for the entire WebContent process, a hard
heap/stack limit, or a device-wide memory guarantee. A fresh view is not
proof of a new PID. A native deadline frees the waiting Python call; dropping
a view is not proof that all WebKit work was killed. Python remains in the
main app process. No private APIs are used. The project owner authorized
removing the Profile/Release build and eval gates for signed device testing.
All three build modes use the same bounded WebKit transport; the smoke
method channel remains Debug-only. This is not approval for App Store
publication. An earlier Debug EJS smoke failed on a physical iPhone; the owner subsequently reported successful Release playback. This is not a new solver-success measurement. Repeat representative EJS and resource/lifecycle validation before public release.
OOM tests are not required on real devices.

## TLS trust on physical devices

The iPhone device smoke reported an empty OpenSSL trust store and verification
code 20. The app now ships the pinned certifi 2026.11.20 wheel (PyPI SHA-256
in runtime.lock.json, MPL-2.0 notices retained). The normal prepare_ios_python.sh command also prepares the wheel. Existing
prepared Python installations need only prepare_ios_certifi.sh. Build
preparation downloads only the pinned artifact; embedding verifies it again before installing
certifi. CPython sets SSL_CERT_FILE to the signed bundle PEM before startup
and checks nonempty CA roots, hostname verification and CERT_REQUIRED before
accepting requests. yt-dlp can use the same installed certifi package. This
is Mozilla public-root trust, not the iOS system Keychain or user-installed
roots. Refresh the pin in reviewed signed app updates. No TLS bypass or
runtime download. Physical-device smoke after the fix reported 113 CA roots and successful verified HTTPS. The owner reported working Release playback; repeat checks for release candidates.

## Validation

On macOS/Xcode/Flutter:

```sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_python.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh
bash packages/tunehub_ytdlp/scripts/prepare_ios_ejs.sh
cd app
flutter pub get
flutter run --debug -d DEVICE --target=tool/ios_python_smoke.dart
```

For real playback and performance evaluation after the Debug smoke:

```sh
flutter run --profile -d DEVICE
flutter run --release -d DEVICE
```

Use the main application, not the Debug-only smoke target, in these modes.

The offline smoke tests eval, Unicode/NUL, limits, a fixed finite 8-second
CPU stall with 5-second native budget, actual worker timeout and fresh-worker
recovery, clone, isolation, hidden host APIs and a local data-URL CSP probe.
Do not run an infinite loop or intentionally exhaust device memory. Confirm
the UI stays responsive during the finite stall. Validate real EJS output,
all three providers, cold/warm latency, combined app/WebContent memory,
content process death recovery, no WebKit network activity, background and
foreground transitions, and physical iPhone audio. Keep native and browser
process measurements separate. The prior direct-JSC simulator numbers do
not apply to this transport. The owner tested the integrated Release application on a physical iPhone; source-wiring CI alone is not device proof. Record fresh native evidence for future changes.

Apple public API references:
- https://developer.apple.com/documentation/webkit/wkwebview/loadsimulatedrequest(_:response:responsedata:)
- https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript(_:arguments:in:in:completionhandler:)
- https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate(_:)
- https://developer.mozilla.org/en-US/docs/Web/API/Worker/terminate
