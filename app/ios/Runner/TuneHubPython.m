#import "TuneHubPython.h"
#import <Python/Python.h>
#import <TargetConditionals.h>
#import <JavaScriptCore/JavaScriptCore.h>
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

// Apple public C API only. Fresh context group per request, no host callbacks.
// This candidate is debug-only: public JSC lacks a hard execution/heap limit.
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

static PyObject *thPythonJSCEval(PyObject *self, PyObject *args) {
    (void)self;
#if !DEBUG
    (void)args;
    PyErr_SetString(PyExc_RuntimeError, "JavaScriptCore experiment is debug-only");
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
    const double started = thMonotonicSeconds();
    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:code
            length:(NSUInteger)sourceLen encoding:NSUTF8StringEncoding];
        if (!text) {
            PyErr_SetString(PyExc_ValueError, "Invalid JavaScript UTF-8");
            return NULL;
        }
        NSUInteger units = text.length;
        JSChar *chars = malloc(MAX(units, (NSUInteger)1) * sizeof(JSChar));
        if (!chars) return PyErr_NoMemory();
        [text getCharacters:chars range:NSMakeRange(0, units)];
        JSStringRef script = JSStringCreateWithCharacters(chars, units);
        free(chars);
        if (!script) return PyErr_NoMemory();
        JSContextGroupRef group = JSContextGroupCreate();
        JSGlobalContextRef ctx = group ? JSGlobalContextCreateInGroup(group, NULL) : NULL;
        JSStringRef shim = JSStringCreateWithUTF8CString(thCloneShim);
        JSValueRef exception = NULL;
        PyObject *result = NULL;
        if (!ctx || !shim) {
            PyErr_NoMemory();
        } else {
            JSEvaluateScript(ctx, shim, NULL, NULL, 1, &exception);
            JSValueRef value = exception ? NULL :
                JSEvaluateScript(ctx, script, NULL, NULL, 1, &exception);
            // This is an elapsed-time rejection, NOT interruption of executing JS.
            if ((thMonotonicSeconds() - started) * 1000.0 > timeoutMs) {
                PyErr_SetString(PyExc_TimeoutError, "JavaScript elapsed budget exceeded");
            } else if (exception || !value) {
                PyErr_SetString(PyExc_RuntimeError, "js_evaluation_failed");
            } else if (!JSValueIsString(ctx, value)) {
                PyErr_SetString(PyExc_TypeError, "JavaScript must return a string");
            } else {
                JSStringRef output = JSValueToStringCopy(ctx, value, &exception);
                if (!output || exception) {
                    PyErr_SetString(PyExc_RuntimeError, "JavaScript string conversion failed");
                } else if (JSStringGetLength(output) > 4 * 1024 * 1024) {
                    PyErr_SetString(PyExc_ValueError, "JavaScript output too large");
                } else {
                    size_t capacity = JSStringGetMaximumUTF8CStringSize(output);
                    char *bytes = malloc(capacity);
                    if (!bytes) {
                        PyErr_NoMemory();
                    } else {
                        size_t written = JSStringGetUTF8CString(output, bytes, capacity);
                        if (!written) {
                            PyErr_SetString(PyExc_RuntimeError, "JavaScript string conversion failed");
                        } else if (written - 1 > 4 * 1024 * 1024) {
                            PyErr_SetString(PyExc_ValueError, "JavaScript output too large");
                        } else {
                            result = PyUnicode_DecodeUTF8(bytes, (Py_ssize_t)(written - 1), "strict");
                        }
                        free(bytes);
                    }
                }
                if (output) JSStringRelease(output);
            }
        }
        if (shim) JSStringRelease(shim);
        JSStringRelease(script);
        if (ctx) JSGlobalContextRelease(ctx);
        if (group) JSContextGroupRelease(group);
        if (result && (thMonotonicSeconds() - started) * 1000.0 > timeoutMs) {
            Py_DECREF(result);
            PyErr_SetString(PyExc_TimeoutError, "JavaScript elapsed budget exceeded");
            result = NULL;
        }
        NSLog(@"TUNEHUB_JSC_EVAL ok=%d elapsed_ms=%.3f", result != NULL,
              (thMonotonicSeconds() - started) * 1000.0);
        return result;
    }
#endif
}

static PyObject *thPythonJSCVersion(PyObject *self, PyObject *unused) {
    (void)self;
    (void)unused;
    // Adapter protocol, not a fabricated WebKit or JavaScriptCore build number.
    return PyUnicode_FromString("1.0.0");
}

static PyMethodDef thJSCMethods[] = {
    {"eval", thPythonJSCEval, METH_VARARGS, "Debug-only synchronous JS, string result."},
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
