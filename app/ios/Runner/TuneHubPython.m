#import "TuneHubPython.h"
#import <Python/Python.h>
#import <TargetConditionals.h>

static PyObject *PyInit__tunehub_quickjs(void);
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

extern void THQJSHeapProbeReset(void);
extern size_t THQJSHeapProbePeak(void);
extern void THQJSHeapProbeRead(size_t *denials, size_t *used, size_t *requested);
#endif

// Called only on the Swift serial worker. Keep CPython alive for the process.
static BOOL attempted = NO;
static BOOL ready = NO;
static BOOL thProductionExtraction = NO;

static BOOL initializePython(void) {
    if (attempted) return ready;
    attempted = YES;
    // Register the statically linked built-in before CPython initialization.
    if (PyImport_AppendInittab("_tunehub_quickjs", PyInit__tunehub_quickjs) != 0) return NO;
    NSString *home = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"python"];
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
    NSString *stdlib = [home stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lib/python%d.%d", PY_MAJOR_VERSION, PY_MINOR_VERSION]];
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
    ready = YES;
    // Release the GIL between calls; the worker may use a different OS thread.
    PyEval_SaveThread();
    return YES;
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
            "import sys, json, ssl, hashlib, zlib, sqlite3, threading, platform\n"
            "_tunehub_calls = globals().get('_tunehub_calls', 0) + 1\n"
            "_tunehub_report = json.dumps({'ok': True, 'python': sys.version.split()[0], "
            "'platform': sys.platform, 'machine': platform.machine(), 'openssl': ssl.OPENSSL_VERSION, "
            "'sha256': hashlib.sha256(b'TuneHub').hexdigest(), 'sqlite': sqlite3.sqlite_version, "
            "'zlib': zlib.ZLIB_RUNTIME_VERSION, 'calls': _tunehub_calls, "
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

// Fixed native-engine evaluation. No qjs CLI, filesystem or OS modules.
#include "quickjs.h"
#include <string.h>
#include <time.h>

typedef struct {
    double deadline;
    BOOL interrupted;
} THQuickJSLimit;

static double thMonotonicSeconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static int thQuickJSInterrupt(JSContext *ctx, void *opaque) {
    (void)ctx;
    THQuickJSLimit *limit = opaque;
    if (thMonotonicSeconds() < limit->deadline) return 0;
    limit->interrupted = YES;
    return 1;
}

static BOOL thQuickJSCheck(JSContext *ctx, const char *code,
                           const char *expected) {
    JSValue value = JS_Eval(ctx, code, strlen(code), "smoke.js", JS_EVAL_TYPE_GLOBAL);
    BOOL ok = NO;
    if (JS_IsException(value)) {
        JSValue exc = JS_GetException(ctx);
        JS_FreeValue(ctx, exc);
        ok = expected == NULL;
    } else if (expected != NULL) {
        const char *actual = JS_ToCString(ctx, value);
        ok = actual && strcmp(actual, expected) == 0;
        if (actual) JS_FreeCString(ctx, actual);
    }
    JS_FreeValue(ctx, value);
    return ok;
}

NSString *THQuickJSSmoke(void) {
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return @"{\"ok\":false,\"error\":\"runtime_init\"}";
    JS_SetMemoryLimit(rt, 64 * 1024 * 1024);
    JS_SetMaxStackSize(rt, 256 * 1024);
    THQuickJSLimit limit = {thMonotonicSeconds() + 2.0, NO};
    JS_SetInterruptHandler(rt, thQuickJSInterrupt, &limit);
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) {
        JS_FreeRuntime(rt);
        return @"{\"ok\":false,\"error\":\"context_init\"}";
    }
    BOOL eval = thQuickJSCheck(ctx,
        "JSON.stringify([Array.from(new Uint8Array([3,1,2])).sort((a,b)=>a-b),"
        "String(2n ** 10n), /a+/g.test('aaa')])", "[[1,2,3],\"1024\",true]");
    BOOL exception = thQuickJSCheck(ctx, "throw new Error('fixed test')", NULL);
    limit.deadline = thMonotonicSeconds() + 0.1;
    limit.interrupted = NO;
    BOOL timeout = thQuickJSCheck(ctx, "while (true) {}", NULL) && limit.interrupted;
    limit.deadline = thMonotonicSeconds() + 2.0;
    limit.interrupted = NO;
    BOOL recovery = thQuickJSCheck(ctx, "String(6 * 7)", "42");
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    NSDictionary *report = @{@"ok": ((eval && exception && timeout && recovery) ? @YES : @NO),
        @"version": [NSString stringWithUTF8String:JS_GetVersion()],
        @"eval": @(eval), @"exception": @(exception),
        @"interrupted": @(timeout), @"recovery": @(recovery)};
    NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    return [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]
        ?: @"{\"ok\":false,\"error\":\"json\"}";
}

// Internal Python API: synchronous JS evaluation with an explicit string result.
// A fresh runtime per call isolates state and makes cleanup deterministic.
// This is not exposed as an arbitrary-code Flutter method.
static PyObject *thPythonQuickJSEval(PyObject *self, PyObject *args) {
    (void)self;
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

#if DEBUG && TARGET_OS_SIMULATOR
    THQJSHeapProbeReset();
#endif
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return PyErr_NoMemory();
    JS_SetMemoryLimit(rt, 256 * 1024 * 1024);
    JS_SetMaxStackSize(rt, 256 * 1024);
    THQuickJSLimit limit = {thMonotonicSeconds() + timeoutMs / 1000.0, NO};
    JS_SetInterruptHandler(rt, thQuickJSInterrupt, &limit);
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) {
        JS_FreeRuntime(rt);
        return PyErr_NoMemory();
    }

#if DEBUG && TARGET_OS_SIMULATOR
    // Local-only diagnostic for the large EJS smoke input. Do not log JS text.
    NSString *diagnosticPath = !thProductionExtraction && sourceLen >= 1024 * 1024
        ? [NSTemporaryDirectory() stringByAppendingPathComponent:@"tunehub-quickjs-error.json"] : nil;
    if (diagnosticPath) [[NSFileManager defaultManager] removeItemAtPath:diagnosticPath error:NULL];
#endif
    PyObject *result = NULL;
    JSValue value = JS_Eval(ctx, code, (size_t)sourceLen, "tunehub.js", JS_EVAL_TYPE_GLOBAL);
#if DEBUG && TARGET_OS_SIMULATOR
    size_t heapDenials = 0, heapUsedAtDenial = 0, heapRequestedTotal = 0;
    THQJSHeapProbeRead(&heapDenials, &heapUsedAtDenial, &heapRequestedTotal);
#endif
    if (JS_IsException(value)) {
        JSValue exc = JS_GetException(ctx);
        // Only fixed categories cross the Python boundary, never raw JS text.
        const char *reason = "js_evaluation_failed";
#if DEBUG && TARGET_OS_SIMULATOR
        JSMemoryUsage usage = {0};
        NSString *exceptionKind = @"other";
        NSString *exceptionText = @"not converted";
        if (diagnosticPath) {
            JS_ComputeMemoryUsage(rt, &usage);
            exceptionKind = JS_IsError(exc) ? @"error" : JS_IsString(exc) ? @"string"
                : JS_IsNull(exc) ? @"null" : JS_IsUndefined(exc) ? @"undefined"
                : JS_IsObject(exc) ? @"object" : @"primitive";
        }
#endif
        if (!limit.interrupted) {
            const char *message = JS_ToCString(ctx, exc);
#if DEBUG && TARGET_OS_SIMULATOR
            if (diagnosticPath) {
                if (message) {
                    size_t length = strlen(message);
                    exceptionText = [[NSString alloc] initWithBytes:message
                        length:MIN(length, (size_t)512) encoding:NSUTF8StringEncoding]
                        ?: @"non-UTF8 or truncated UTF-8";
                } else {
                    exceptionText = @"JS_ToCString returned NULL";
                }
            }
#endif
            if (message) {
                if (strstr(message, "stack overflow") || strstr(message, "recursion")) reason = "js_stack_overflow";
                else if (strstr(message, "out of memory")) reason = "js_out_of_memory";
                else if (strstr(message, "Expected one EJS result")) reason = "js_console_contract";
                else if (strstr(message, "ReferenceError")) reason = "js_reference_error";
                else if (strstr(message, "SyntaxError")) reason = "js_syntax_error";
                else if (strstr(message, "TypeError")) reason = "js_type_error";
                else if (strstr(message, "RangeError")) reason = "js_range_error";
                JS_FreeCString(ctx, message);
            } else {
                JSValue secondary = JS_GetException(ctx);
                JS_FreeValue(ctx, secondary);
            }
        }
#if DEBUG && TARGET_OS_SIMULATOR
        if (diagnosticPath) {
            NSDictionary *details = @{
                @"exception_kind": exceptionKind, @"exception_message": exceptionText,
                @"source_bytes": @(sourceLen), @"malloc_bytes": @(usage.malloc_size),
                @"malloc_limit_bytes": @(usage.malloc_limit), @"memory_used_bytes": @(usage.memory_used_size),
                @"heap_limit_denials": @(heapDenials),
                @"heap_used_at_first_denial": @(heapUsedAtDenial),
                @"heap_requested_total_at_first_denial": @(heapRequestedTotal),
                @"stack_limit_bytes": @(256 * 1024), @"interrupted": @(limit.interrupted),
                @"category": [NSString stringWithUTF8String:reason]
            };
            NSData *data = [NSJSONSerialization dataWithJSONObject:details options:NSJSONWritingPrettyPrinted error:NULL];
            [data writeToFile:diagnosticPath atomically:YES];
        }
#endif
        JS_FreeValue(ctx, exc);
        PyErr_SetString(limit.interrupted ? PyExc_TimeoutError : PyExc_RuntimeError,
                        limit.interrupted ? "JavaScript deadline exceeded" : reason);
    } else if (!JS_IsString(value)) {
        PyErr_SetString(PyExc_TypeError, "JavaScript must return a string");
    } else {
        size_t outputLen = 0;
        const char *output = JS_ToCStringLen(ctx, &outputLen, value);
        if (!output) {
            JSValue exc = JS_GetException(ctx);
            JS_FreeValue(ctx, exc);
            PyErr_SetString(PyExc_RuntimeError, "JavaScript string conversion failed");
        } else {
            if (outputLen > 4 * 1024 * 1024) {
                PyErr_SetString(PyExc_ValueError, "JavaScript output too large");
            } else {
                result = PyUnicode_DecodeUTF8(output, (Py_ssize_t)outputLen, "strict");
            }
            JS_FreeCString(ctx, output);
        }
    }
    JS_FreeValue(ctx, value);
#if DEBUG && TARGET_OS_SIMULATOR
    if (diagnosticPath) {
        JSMemoryUsage endUsage = {0};
        JS_ComputeMemoryUsage(rt, &endUsage);
        THQJSHeapProbeRead(&heapDenials, &heapUsedAtDenial, &heapRequestedTotal);
        NSDictionary *heapReport = @{
            @"ok": (result ? @YES : @NO),
            @"source_bytes": @(sourceLen),
            @"peak_heap_bytes": @(THQJSHeapProbePeak()),
            @"heap_limit_bytes": @(endUsage.malloc_limit),
            @"heap_before_context_free_bytes": @(endUsage.malloc_size),
            @"heap_limit_denials": @(heapDenials),
            @"interrupted": @(limit.interrupted)
        };
        NSData *heapJSON = [NSJSONSerialization dataWithJSONObject:heapReport options:0 error:NULL];
        if (heapJSON) {
            NSString *heapPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"tunehub-quickjs-heap.json"];
            [heapJSON writeToFile:heapPath atomically:YES];
            NSLog(@"TUNEHUB_QJS_HEAP %@", [[NSString alloc] initWithData:heapJSON encoding:NSUTF8StringEncoding]);
        }
    }
#endif
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    return result;
}

static PyObject *thPythonQuickJSVersion(PyObject *self, PyObject *unused) {
    (void)self;
    (void)unused;
    return PyUnicode_FromString(JS_GetVersion());
}

static PyMethodDef thQuickJSMethods[] = {
    {"eval", thPythonQuickJSEval, METH_VARARGS, "Evaluate synchronous JS returning a string; optional timeout in ms."},
    {"version", thPythonQuickJSVersion, METH_NOARGS, "Return the linked QuickJS version."},
    {NULL, NULL, 0, NULL}
};

static struct PyModuleDef thQuickJSModule = {
    PyModuleDef_HEAD_INIT, "_tunehub_quickjs", NULL, -1, thQuickJSMethods
};

static PyObject *PyInit__tunehub_quickjs(void) {
    return PyModule_Create(&thQuickJSModule);
}

NSString *THPythonQuickJSSmoke(void) {
    return runPythonReport(
        "import json\n"
        "try:\n"
        "    import tunehub_quickjs_smoke\n"
        "    _tunehub_report = json.dumps(tunehub_quickjs_smoke.run())\n"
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
    thProductionExtraction = YES;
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
    thProductionExtraction = NO;
    PyGILState_Release(gil);
    return result;
}
