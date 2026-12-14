#import "TuneHubPython.h"
#import <Python/Python.h>
#import <TargetConditionals.h>
#import <WebKit/WebKit.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <time.h>

static PyObject *PyInit__tunehub_jsc(void);
#if DEBUG && TARGET_OS_SIMULATOR
#include <mach/mach.h>
#include <mach/task_info.h>

// Physical footprint is process-wide, not just the JavaScript heap.
// A failed measurement is null, never an artificial zero.
static id thProcessFootprintBytes(void) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO,
                                (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS || count < TASK_VM_INFO_REV1_COUNT) return [NSNull null];
    return @(info.phys_footprint);
}

#endif

// Called only on the Swift serial worker. Keep CPython alive for the process.
static BOOL attempted = NO;
static BOOL ready = NO;

static BOOL initializePython(void) {
    if (attempted) return ready;
    attempted = YES;
    // Register the internal system JavaScriptCore adapter before CPython initialization.
    if (PyImport_AppendInittab("_tunehub_jsc", PyInit__tunehub_jsc) != 0) return NO;
    NSString *home = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"python"];
    // iOS does not expose an OpenSSL-compatible system CA directory to CPython.
    // Use the pinned certifi PEM embedded before final app signing, not a
    // developer machine path or an unverified download at runtime.
    NSString *stdlib = [home stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lib/python%d.%d", PY_MAJOR_VERSION, PY_MINOR_VERSION]];
    NSString *ca = [stdlib stringByAppendingPathComponent:@"site-packages/certifi/cacert.pem"];
    if (![NSFileManager.defaultManager isReadableFileAtPath:ca] ||
        setenv("SSL_CERT_FILE", ca.fileSystemRepresentation, 1) != 0) return NO;
    PyPreConfig pre;
    PyPreConfig_InitIsolatedConfig(&pre);
    pre.utf8_mode = 1;
    PyStatus status = Py_PreInitialize(&pre);
    if (PyStatus_Exception(status)) return NO;
    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.write_bytecode = 0;
    config.site_import = 0;
    config.install_signal_handlers = 0;
    config.buffered_stdio = 0;
    config.parse_argv = 0;
    status = PyConfig_SetBytesString(&config, &config.home, home.fileSystemRepresentation);
    if (!PyStatus_Exception(status)) {
        status = PyConfig_SetBytesString(&config, &config.program_name, "TuneHub");
    }
    // The framework loader can resolve bundled extension markers directly.
    // Supply every import root explicitly and skip site customization.
    config.module_search_paths_set = 1;
    for (NSString *path in @[stdlib,
                             [stdlib stringByAppendingPathComponent:@"lib-dynload"],
                             [stdlib stringByAppendingPathComponent:@"site-packages"]]) {
        if (PyStatus_Exception(status)) break;
        wchar_t *decoded = Py_DecodeLocale(path.fileSystemRepresentation, NULL);
        if (!decoded) {
            status = PyStatus_Error("bundle_path_invalid");
            break;
        }
        status = PyWideStringList_Append(&config.module_search_paths, decoded);
        PyMem_RawFree(decoded);
    }
    if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return NO;
    // Fail closed if the signed bundle did not actually establish a trust store.
    // Use the C API without PyRun_SimpleString's automatic traceback printing.
    PyObject *globals = PyDict_New();
    PyObject *checked = globals ? PyRun_String(
        "import ssl, certifi, os\n"
        "if not os.path.samefile(certifi.where(), os.environ['SSL_CERT_FILE']):\n"
        "    raise RuntimeError('CA path mismatch')\n"
        "ctx = ssl.create_default_context()\n"
        "if (ctx.cert_store_stats()['x509_ca'] <= 0 or "
        "ctx.verify_mode != ssl.CERT_REQUIRED or not ctx.check_hostname):\n"
        "    raise RuntimeError('CA trust unavailable')\n",
        Py_file_input, globals, globals) : NULL;
    ready = checked != NULL;
    Py_XDECREF(checked);
    Py_XDECREF(globals);
    if (PyErr_Occurred()) PyErr_Clear();
    // Release the GIL between calls; the worker may use a different OS thread.
    PyEval_SaveThread();
    return ready;
}

static NSString *runPythonReport(const char *code) {
    if (!initializePython()) return @"{\"ok\":false,\"error\":\"python_init_failed\"}";
    PyGILState_STATE gil = PyGILState_Ensure();
    NSString *result = @"{\"ok\":false,\"error\":\"python_smoke_failed\"}";
    PyObject *main = PyImport_AddModule("__main__"); // borrowed
    PyObject *globals = main ? PyModule_GetDict(main) : NULL;
    if (globals) {
        PyObject *run = PyRun_String(code, Py_file_input, globals, globals);
        if (run) {
            Py_DECREF(run);
            PyObject *report = PyDict_GetItemString(globals, "_tunehub_report"); // borrowed
            if (report && PyUnicode_Check(report)) {
                const char *utf8 = PyUnicode_AsUTF8(report);
                if (utf8) result = [NSString stringWithUTF8String:utf8];
            }
        }
    }
    // Do not log raw Python errors or arbitrary data in the native bridge.
    if (PyErr_Occurred()) PyErr_Clear();
    PyGILState_Release(gil);
    return result;
}

NSString *THPythonSmoke(void) {
    return runPythonReport(
            "import sys, json, ssl, hashlib, zlib, sqlite3, threading, platform, certifi\n"
            "_tunehub_calls = globals().get('_tunehub_calls', 0) + 1\n"
            "_tunehub_report = json.dumps({'ok': True, 'python': sys.version.split()[0], "
            "'platform': sys.platform, 'machine': platform.machine(), 'openssl': ssl.OPENSSL_VERSION, "
            "'sha256': hashlib.sha256(b'TuneHub').hexdigest(), 'sqlite': sqlite3.sqlite_version, "
            "'zlib': zlib.ZLIB_RUNTIME_VERSION, 'calls': _tunehub_calls, 'certifi': certifi.__version__, "
            "'default_ca_count': ssl.create_default_context().cert_store_stats()['x509_ca']})\n");
}

NSString *THPythonEngineInventory(void) {
    return runPythonReport(
        "import json\n"
        "from tunehub_embedded_extract import ios_engine_versions\n"
        "_tunehub_report = json.dumps(ios_engine_versions())\n");
}

NSString *THPythonHTTPSSmoke(void) {
    return runPythonReport(
        "import json, ssl, urllib.request, urllib.parse\n"
        "def _tunehub_https_smoke():\n"
        "    try:\n"
        "        ctx = ssl.create_default_context()\n"
        "        if not ctx.check_hostname or ctx.verify_mode != ssl.CERT_REQUIRED:\n"
        "            return {'ok': False, 'error': 'verification_disabled'}\n"
        "        request = urllib.request.Request('https://www.python.org/', headers={'User-Agent': 'TuneHub-iOS-smoke/1'})\n"
        "        with urllib.request.urlopen(request, context=ctx, timeout=15) as response:\n"
        "            secure = urllib.parse.urlsplit(response.geturl()).scheme == 'https'\n"
        "            return {'ok': secure and 200 <= response.status < 300 and bool(response.read(1)), "
        "'status': response.status, 'verify_hostname': ctx.check_hostname, "
        "'verify_required': ctx.verify_mode == ssl.CERT_REQUIRED}\n"
        "    except Exception as exc:\n"
        "        reason = getattr(exc, 'reason', exc)\n"
        "        return {'ok': False, 'error': type(exc).__name__, 'reason': type(reason).__name__, "
        "'verify_code': getattr(reason, 'verify_code', None), 'http_status': getattr(exc, 'code', None)}\n"
        "_tunehub_report = json.dumps(_tunehub_https_smoke())\n");
}

NSString *THPythonSoundCloudSmoke(void) {
    return runPythonReport(
        "import json\n"
        "try:\n"
        "    import tunehub_soundcloud_smoke\n"
        "    _tunehub_report = json.dumps(tunehub_soundcloud_smoke.run())\n"
        "except Exception as exc:\n"
        "    _tunehub_report = json.dumps({'ok': False, 'stage': 'bridge_import', 'error': type(exc).__name__})\n");
}

// AST clone fallback for iOS versions without native structuredClone.
// This candidate uses system JavaScriptCore in a WebKit worker, not a JSContext.
static const char thCloneShim[] =
    "if (typeof globalThis.structuredClone !== 'function') {\n"
    "globalThis.structuredClone = function(value) {\n"
    "const seen = new Map();\n"
    "function clone(x) {\n"
    "if (x === null || typeof x !== 'object') {\n"
    "if (typeof x === 'function' || typeof x === 'symbol')\n"
    "throw new TypeError('Unsupported clone value');\n"
    "return x;\n"
    "}\n"
    "if (seen.has(x)) return seen.get(x);\n"
    "if (x instanceof RegExp) {\n"
    "const out = new RegExp(x.source, x.flags);\n"
    "seen.set(x, out);\n"
    "return out;\n"
    "}\n"
    "if (x instanceof Date) {\n"
    "const out = new Date(x.getTime());\n"
    "seen.set(x, out);\n"
    "return out;\n"
    "}\n"
    "const array = Array.isArray(x);\n"
    "const proto = Object.getPrototypeOf(x);\n"
    "if (!array && proto !== Object.prototype && proto !== null)\n"
    "throw new TypeError('Unsupported clone object');\n"
    "const out = array ? new Array(x.length) : {};\n"
    "seen.set(x, out);\n"
    "for (const key of Object.keys(x)) {\n"
    "const descriptor = Object.getOwnPropertyDescriptor(x, key);\n"
    "if (!descriptor || !('value' in descriptor))\n"
    "throw new TypeError('Unsupported clone accessor');\n"
    "Object.defineProperty(out, key, {\n"
    "value: clone(descriptor.value),\n"
    "enumerable: true, configurable: true, writable: true\n"
    "});\n"
    "}\n"
    "return out;\n"
    "}\n"
    "return clone(value);\n"
    "};\n"
    "}\n";

static double thMonotonicSeconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

#if DEBUG
// The only page is a simulated, locally supplied document. No actual request
// is sent to this origin. CSP is inherited by its blob dedicated worker.
// Content rules and the navigation delegate add independent network controls.
static NSString * const thWorkerOrigin = @"https://tunehub.invalid/runtime";
static NSString * const thWorkerCSP =
    @"default-src 'none'; script-src 'unsafe-eval'; worker-src blob:; child-src blob:; "
     "connect-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; "
     "form-action 'none'; img-src 'none'; media-src 'none'; style-src 'none'";

// Hide ambient browser entry points before evaluation. This is defense in depth,
// not a capability proof against hostile JavaScript; CSP and content rules remain
// active. Capture the sole response sender and encoder before running the input.
static NSString * const thWorkerBootstrap =
    @"(function(){\n'use strict';\n"
     "const send = self.postMessage.bind(self);\n"
     "const evaluate = (0, eval);\n"
     "const encoder = new TextEncoder();\n"
     "const encode = encoder.encode.bind(encoder);\n"
     "const dispatch = event => {\n"
     "  self.onmessage = null;\n"
     "  try {\n"
     "    for (const key of ['fetch','XMLHttpRequest','WebSocket','WebSocketStream',"
     "'WebTransport','EventSource','importScripts','Worker','SharedWorker',"
     "'BroadcastChannel','MessageChannel','RTCPeerConnection','indexedDB',"
     "'caches','postMessage','close','setTimeout','setInterval']) {\n"
     "      Object.defineProperty(self, key, {value:undefined,writable:false,configurable:false});\n"
     "    }\n"
     "    const value = evaluate(event.data);\n"
     "    if (typeof value !== 'string') { send({status:'type'}); return; }\n"
     "    if (value.length > 4194304 || encode(value).byteLength > 4194304) {\n"
     "      send({status:'limit'}); return;\n"
     "    }\n"
     "    send({status:'ok',value});\n"
     "  } catch (_) { send({status:'error'}); }\n"
     "};\n"
     "self.onmessage = dispatch;\n})();\n";

// The page runs only this fixed wrapper. EJS is a structured argument, never
// interpolated into HTML or executed on the document's event loop.
static NSString * const thWorkerPage =
    @"return await new Promise(resolve => {\n"
     "  let worker, url, timer, finished = false;\n"
     "  const finish = (reply) => {\n"
     "    if (finished) return;\n"
     "    finished = true;\n"
     "    clearTimeout(timer);\n"
     "    if (worker) worker.terminate();\n"
     "    if (url) URL.revokeObjectURL(url);\n"
     "    resolve(reply);\n"
     "  };\n"
     "  try {\n"
     "    url = URL.createObjectURL(new Blob([bootstrap], {type:'text/javascript'}));\n"
     "    worker = new Worker(url);\n"
     "    worker.onmessage = event => {\n"
     "      const reply = event.data;\n"
     "      if (!reply || !['ok','type','limit','error'].includes(reply.status)) {\n"
     "        finish({status:'error'}); return;\n"
     "      }\n"
     "      if (reply.status !== 'ok') { finish({status:reply.status}); return; }\n"
     "      if (typeof reply.value !== 'string') { finish({status:'type'}); return; }\n"
     "      if (reply.value.length > 4194304 || new TextEncoder().encode(reply.value).byteLength > 4194304) {\n"
     "        finish({status:'limit'}); return;\n"
     "      }\n"
     "      finish({status:'ok',value:reply.value});\n"
     "    };\n"
     "    worker.onerror = event => { event.preventDefault(); finish({status:'error'}); };\n"
     "    worker.onmessageerror = () => finish({status:'error'});\n"
     "    timer = setTimeout(() => finish({status:'timeout'}), budget);\n"
     "    worker.postMessage(source);\n"
     "  } catch (_) { finish({status:'error'}); }\n"
     "});";

// If the native wait expires without a reply, do not create more potentially
// wedged WebKit work in this app session. A normal Worker.terminate response
// can recover on the next call. This is not a public process-kill/heap API.
static atomic_bool thWorkerQuarantined = ATOMIC_VAR_INIT(false);
static WKContentRuleList *thWorkerRules; // main thread only, fixed public rules

@interface THWebWorkerJob : NSObject <WKNavigationDelegate>
@property(nonatomic, strong) WKWebView *view;
@property(nonatomic, strong) dispatch_semaphore_t done;
@property(nonatomic, copy) NSString *source;
@property(nonatomic, copy) NSString *status;
@property(nonatomic, copy) NSString *output;
@property(nonatomic) double deadline;
@property(nonatomic) BOOL completed;
@property(nonatomic) BOOL initialNavigationAllowed;
- (void)start;
- (void)finish:(NSString *)status output:(NSString *)output;
@end

@implementation THWebWorkerJob
- (void)finish:(NSString *)status output:(NSString *)output {
    // Main queue only. Late navigation/evaluation callbacks cannot signal twice.
    if (self.completed) return;
    self.completed = YES;
    self.status = status;
    self.output = output;
    self.source = nil;
    self.view.navigationDelegate = nil;
    [self.view stopLoading];
    self.view = nil;
    dispatch_semaphore_signal(self.done);
}

- (void)openPage {
    if (self.completed) return;
    if (atomic_load(&thWorkerQuarantined) || thMonotonicSeconds() >= self.deadline) {
        [self finish:@"host_timeout" output:nil];
        return;
    }
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    [config.userContentController addContentRuleList:thWorkerRules];
    self.view = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.view.navigationDelegate = self;
    if (@available(iOS 16.4, *)) self.view.inspectable = NO;
    NSURL *origin = [NSURL URLWithString:thWorkerOrigin];
    NSURLRequest *request = [NSURLRequest requestWithURL:origin];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:origin
        statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{
            @"Content-Type": @"text/html; charset=utf-8",
            @"Content-Security-Policy": thWorkerCSP,
            @"Cache-Control": @"no-store",
            @"Referrer-Policy": @"no-referrer"
        }];
    NSData *html = [@"<!doctype html><html><head><meta charset=utf-8></head><body></body></html>"
        dataUsingEncoding:NSUTF8StringEncoding];
    if (!response || ![self.view loadSimulatedRequest:request response:response responseData:html]) {
        [self finish:@"error" output:nil];
    }
}

- (void)start {
    if (atomic_load(&thWorkerQuarantined) || thMonotonicSeconds() >= self.deadline) {
        [self finish:@"host_timeout" output:nil];
        return;
    }
    if (thWorkerRules) {
        [self openPage];
        return;
    }
    // WebKit's content blocker grammar is deliberately simple. Permit only
    // the fixed synthetic document; other network/file requests are blocked.
    NSString *rules = @"["
        "{\"trigger\":{\"url-filter\":\"^http\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^ws\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^ftp\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^file\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^https://tunehub[.]invalid/runtime$\","
        "\"resource-type\":[\"document\"]},\"action\":{\"type\":\"ignore-previous-rules\"}}"
        "]";
    __weak THWebWorkerJob *weakJob = self;
    [[WKContentRuleListStore defaultStore] compileContentRuleListForIdentifier:@"tunehub-offline-worker-v1"
        encodedContentRuleList:rules completionHandler:^(WKContentRuleList *list, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            THWebWorkerJob *job = weakJob;
            if (!job || job.completed) return;
            if (error || !list) { [job finish:@"error" output:nil]; return; }
            thWorkerRules = list;
            [job openPage];
        });
    }];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL allowed = !self.completed && !self.initialNavigationAllowed &&
        action.targetFrame.isMainFrame &&
        [action.request.URL.absoluteString isEqualToString:thWorkerOrigin];
    if (allowed) self.initialNavigationAllowed = YES;
    decisionHandler(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (self.completed || webView != self.view) return;
    if (![webView.URL.absoluteString isEqualToString:thWorkerOrigin]) {
        [self finish:@"error" output:nil];
        return;
    }
    double remainingMs = (self.deadline - thMonotonicSeconds()) * 1000.0;
    // Reserve time for worker termination and IPC; native wait is independent
    // of the page timer, which may be throttled or stop running.
    if (remainingMs <= 500) {
        [self finish:@"host_timeout" output:nil];
        return;
    }
    NSString *clone = [NSString stringWithUTF8String:thCloneShim];
    NSString *bootstrap = [thWorkerBootstrap stringByAppendingString:clone];
    __weak THWebWorkerJob *weakJob = self;
    [webView callAsyncJavaScript:thWorkerPage arguments:@{
        @"source": self.source, @"bootstrap": bootstrap,
        @"budget": @((int)(remainingMs - 500))
    } inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
        THWebWorkerJob *job = weakJob;
        if (!job || job.completed) return;
        if (error || ![value isKindOfClass:NSDictionary.class]) {
            [job finish:@"error" output:nil];
            return;
        }
        NSDictionary *reply = value;
        NSString *status = reply[@"status"];
        if (![status isKindOfClass:NSString.class] ||
            ![@[@"ok", @"type", @"limit", @"error", @"timeout"] containsObject:status]) {
            [job finish:@"error" output:nil];
            return;
        }
        NSString *output = nil;
        if ([status isEqualToString:@"ok"]) {
            output = reply[@"value"];
            if (![output isKindOfClass:NSString.class]) {
                [job finish:@"type" output:nil];
                return;
            }
            if (output.length > 4 * 1024 * 1024 ||
                [output lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 4 * 1024 * 1024) {
                [job finish:@"limit" output:nil];
                return;
            }
        }
        [job finish:status output:output];
    }];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    [self finish:@"terminated" output:nil];
}
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self finish:@"error" output:nil];
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self finish:@"error" output:nil];
}
@end
#endif

static PyObject *thPythonJSCEval(PyObject *self, PyObject *args) {
    (void)self;
#if !DEBUG
    (void)args;
    PyErr_SetString(PyExc_RuntimeError, "WebKit JavaScript experiment is debug-only");
    return NULL;
#else
    PyObject *source = NULL;
    int timeoutMs = 5000;
    if (!PyArg_ParseTuple(args, "U|i:eval", &source, &timeoutMs)) return NULL;
    if (timeoutMs < 1 || timeoutMs > 30000) {
        PyErr_SetString(PyExc_ValueError, "timeout_ms must be 1..30000");
        return NULL;
    }
    Py_ssize_t sourceLen = 0;
    const char *code = PyUnicode_AsUTF8AndSize(source, &sourceLen);
    if (!code) return NULL;
    if (sourceLen > 8 * 1024 * 1024) {
        PyErr_SetString(PyExc_ValueError, "JavaScript input too large");
        return NULL;
    }
    if ([NSThread isMainThread] || atomic_load(&thWorkerQuarantined)) {
        PyErr_SetString(PyExc_RuntimeError, "JavaScript worker unavailable");
        return NULL;
    }
    const double started = thMonotonicSeconds();
    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:code
            length:(NSUInteger)sourceLen encoding:NSUTF8StringEncoding];
        if (!text) {
            PyErr_SetString(PyExc_ValueError, "Invalid JavaScript UTF-8");
            return NULL;
        }
        THWebWorkerJob *job = [THWebWorkerJob new];
        job.source = text;
        job.done = dispatch_semaphore_create(0);
        job.deadline = started + (double)timeoutMs / 1000.0;
        // Capture the wait deadline before enqueueing any UI work.
        int64_t remainingNs = (int64_t)MAX(0.0, (job.deadline - thMonotonicSeconds()) * 1e9);
        dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, remainingNs);
        dispatch_async(dispatch_get_main_queue(), ^{ [job start]; });
        // No Python objects or GIL-dependent work in any WebKit callback.
        PyThreadState *thread = PyEval_SaveThread();
        long expired = dispatch_semaphore_wait(job.done, deadline);
        if (expired) {
            atomic_store(&thWorkerQuarantined, true);
            dispatch_async(dispatch_get_main_queue(), ^{ [job finish:@"host_timeout" output:nil]; });
        }
        PyEval_RestoreThread(thread);
        PyObject *result = NULL;
        if (expired) {
            PyErr_SetString(PyExc_TimeoutError, "JavaScript host deadline exceeded");
        } else if ([job.status isEqualToString:@"timeout"]) {
            PyErr_SetString(PyExc_TimeoutError, "JavaScript worker deadline exceeded");
        } else if ([job.status isEqualToString:@"host_timeout"] ||
                   thMonotonicSeconds() >= job.deadline) {
            PyErr_SetString(PyExc_TimeoutError, "JavaScript host deadline exceeded");
        } else if ([job.status isEqualToString:@"type"]) {
            PyErr_SetString(PyExc_TypeError, "JavaScript must return a string");
        } else if ([job.status isEqualToString:@"limit"]) {
            PyErr_SetString(PyExc_ValueError, "JavaScript output too large");
        } else if ([job.status isEqualToString:@"ok"]) {
            NSData *bytes = [job.output dataUsingEncoding:NSUTF8StringEncoding];
            if (!bytes || bytes.length > 4 * 1024 * 1024) {
                PyErr_SetString(PyExc_ValueError, "Invalid JavaScript output");
            } else {
                result = PyUnicode_DecodeUTF8(bytes.length ? bytes.bytes : "",
                    (Py_ssize_t)bytes.length, "strict");
            }
        } else {
            PyErr_SetString(PyExc_RuntimeError, "js_evaluation_failed");
        }
        NSLog(@"TUNEHUB_JSC_WORKER ok=%d elapsed_ms=%.3f", result != NULL,
              (thMonotonicSeconds() - started) * 1000.0);
        return result;
    }
#endif
}

static PyObject *thPythonJSCTransport(PyObject *self, PyObject *unused) {
    (void)self;
    (void)unused;
    return PyUnicode_FromString("webkit_worker");
}

static PyObject *thPythonJSCVersion(PyObject *self, PyObject *unused) {
    (void)self;
    (void)unused;
    // Adapter protocol, not a fabricated WebKit or JavaScriptCore build number.
    return PyUnicode_FromString("1.0.0");
}

static PyMethodDef thJSCMethods[] = {
    {"eval", thPythonJSCEval, METH_VARARGS, "Debug-only WebKit worker JS, string result."},
    {"transport", thPythonJSCTransport, METH_NOARGS, "Return the adapter transport."},
    {"version", thPythonJSCVersion, METH_NOARGS, "Return TuneHub JSC adapter version."},
    {NULL, NULL, 0, NULL}
};
static struct PyModuleDef thJSCModule = {
    PyModuleDef_HEAD_INIT, "_tunehub_jsc", NULL, -1, thJSCMethods
};
static PyObject *PyInit__tunehub_jsc(void) {
    return PyModule_Create(&thJSCModule);
}

NSString *THPythonJSCSmoke(void) {
    return runPythonReport(
        "import json\n"
        "try:\n"
        "    import tunehub_jsc_smoke\n"
        "    _tunehub_report = json.dumps(tunehub_jsc_smoke.run())\n"
        "except Exception as exc:\n"
        "    _tunehub_report = json.dumps({'ok': False, 'error': type(exc).__name__})\n");
}

NSString *THPythonEJSSmoke(void) {
#if DEBUG && TARGET_OS_SIMULATOR
    id footprintBefore = thProcessFootprintBytes();
#endif
    NSString *report = runPythonReport(
        "import json\n"
        "try:\n"
        "    import tunehub_ejs_smoke\n"
        "    _tunehub_report = json.dumps(tunehub_ejs_smoke.run())\n"
        "except Exception as exc:\n"
        "    _tunehub_report = json.dumps({'ok': False, 'stage': 'bridge_import', 'error': type(exc).__name__})\n");
#if DEBUG && TARGET_OS_SIMULATOR
    id footprintAfter = thProcessFootprintBytes();
    NSData *data = [report dataUsingEncoding:NSUTF8StringEncoding];
    id object = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if ([object isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *metrics = [object mutableCopy];
        metrics[@"process_footprint_before_bytes"] = footprintBefore;
        metrics[@"process_footprint_after_bytes"] = footprintAfter;
        NSData *encoded = [NSJSONSerialization dataWithJSONObject:metrics options:0 error:NULL];
        if (encoded) {
            return [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding] ?: report;
        }
    }
#endif
    return report;
}

// Production path: fixed module/function and a Python Unicode argument.
// Never interpolate a URL into Python code or keep the result in __main__.
NSString *THPythonExtract(NSString *url) {
    if (!initializePython()) return @"{\"ok\":false,\"error\":\"python_init_failed\"}";
    PyGILState_STATE gil = PyGILState_Ensure();
    NSString *result = @"{\"ok\":false,\"error\":\"engine_failed\"}";
    NSData *input = [url dataUsingEncoding:NSUTF8StringEncoding];
    PyObject *module = PyImport_ImportModule("tunehub_embedded_extract");
    PyObject *function = module ? PyObject_GetAttrString(module, "extract_json") : NULL;
    PyObject *argument = input ? PyUnicode_DecodeUTF8(input.bytes, (Py_ssize_t)input.length, "strict") : NULL;
    PyObject *reply = function && argument && PyCallable_Check(function)
        ? PyObject_CallFunctionObjArgs(function, argument, NULL) : NULL;
    if (reply && PyUnicode_Check(reply)) {
        Py_ssize_t length = 0;
        const char *bytes = PyUnicode_AsUTF8AndSize(reply, &length);
        if (bytes && length > 16 * 1024 * 1024) {
            result = @"{\"ok\":false,\"error\":\"output_limit\"}";
        } else if (bytes) {
            result = [[NSString alloc] initWithBytes:bytes length:(NSUInteger)length
                                          encoding:NSUTF8StringEncoding] ?: result;
        }
    }
    Py_XDECREF(reply);
    Py_XDECREF(argument);
    Py_XDECREF(function);
    Py_XDECREF(module);
    if (PyErr_Occurred()) PyErr_Clear();
    PyGILState_Release(gil);
    return result;
}
