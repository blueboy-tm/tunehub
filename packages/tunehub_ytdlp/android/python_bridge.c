/* Android CPython bridge. No arbitrary Python execution from the UI. */
#include <Python.h>
#include <jni.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <android/log.h>

/* Public OpenSSL 3 EVP ABI. The signed CPython Android bundle already ships
 * libcrypto_python.so. Its SDK archive does not ship the OpenSSL headers. */
typedef struct ossl_lib_ctx_st OSSL_LIB_CTX;
typedef struct engine_st ENGINE;
typedef struct evp_pkey_st EVP_PKEY;
typedef struct evp_pkey_ctx_st EVP_PKEY_CTX;
typedef struct evp_md_st EVP_MD;
typedef struct evp_md_ctx_st EVP_MD_CTX;
extern EVP_PKEY *EVP_PKEY_new_raw_public_key_ex(OSSL_LIB_CTX *, const char *, const char *,
                                               const unsigned char *, size_t);
extern void EVP_PKEY_free(EVP_PKEY *);
extern EVP_MD_CTX *EVP_MD_CTX_new(void);
extern void EVP_MD_CTX_free(EVP_MD_CTX *);
extern int EVP_DigestVerifyInit(EVP_MD_CTX *, EVP_PKEY_CTX **, const EVP_MD *, ENGINE *, EVP_PKEY *);
extern int EVP_DigestVerify(EVP_MD_CTX *, const unsigned char *, size_t,
                            const unsigned char *, size_t);
extern int EVP_Q_digest(OSSL_LIB_CTX *, const char *, const char *, const void *, size_t,
                        unsigned char *, size_t *);
extern void ERR_clear_error(void);

JNIEXPORT jboolean JNICALL
Java_dev_tunehub_app_ModularEnginePackage_nativeVerifyEd25519(
    JNIEnv *env, jobject self, jbyteArray key, jbyteArray message, jbyteArray signature) {
    (void)self;
    if (!key || !message || !signature || (*env)->GetArrayLength(env, key) != 32 ||
        (*env)->GetArrayLength(env, signature) != 64) return JNI_FALSE;
    const jsize size = (*env)->GetArrayLength(env, message);
    if (size <= 0 || size > 16384) return JNI_FALSE;
    unsigned char raw[32], sig[64], data[16384];
    (*env)->GetByteArrayRegion(env, key, 0, 32, (jbyte *)raw);
    (*env)->GetByteArrayRegion(env, signature, 0, 64, (jbyte *)sig);
    (*env)->GetByteArrayRegion(env, message, 0, size, (jbyte *)data);
    if ((*env)->ExceptionCheck(env)) return JNI_FALSE;
    ERR_clear_error();
    EVP_PKEY *pkey = EVP_PKEY_new_raw_public_key_ex(NULL, "ED25519", NULL, raw, sizeof(raw));
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    int verified = pkey && ctx && EVP_DigestVerifyInit(ctx, NULL, NULL, NULL, pkey) == 1 &&
        EVP_DigestVerify(ctx, sig, sizeof(sig), data, (size_t)size) == 1;
    EVP_MD_CTX_free(ctx);
    EVP_PKEY_free(pkey);
    ERR_clear_error();
    return verified ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jbyteArray JNICALL
Java_dev_tunehub_app_ModularEnginePackage_nativeSha3(JNIEnv *env, jobject self, jbyteArray message) {
    (void)self;
    if (!message) return NULL;
    const jsize size = (*env)->GetArrayLength(env, message);
    if (size > 4 * 1024 * 1024) return NULL;
    jbyte *data = (*env)->GetByteArrayElements(env, message, NULL);
    if (!data) return NULL;
    unsigned char digest[64];
    size_t length = 0;
    ERR_clear_error();
    const int ok = EVP_Q_digest(NULL, "SHA3-512", NULL, data, (size_t)size, digest, &length);
    ERR_clear_error();
    (*env)->ReleaseByteArrayElements(env, message, data, JNI_ABORT);
    if (ok != 1 || length != sizeof(digest)) return NULL;
    jbyteArray result = (*env)->NewByteArray(env, (jsize)length);
    if (result) (*env)->SetByteArrayRegion(env, result, 0, (jsize)length, (const jbyte *)digest);
    return result;
}


static PyObject *PyInit__tunehub_v8(void);
static double monotonic_seconds(void);
static _Thread_local JNIEnv *js_env = NULL;

/* Process lifetime interpreter, serialized even across Activity recreation. */
static pthread_mutex_t runtime_lock = PTHREAD_MUTEX_INITIALIZER;
static int runtime_state = 0; /* 0 = new, 1 = initialized, -1 = failed */

static int initialize_python(const char *home) {
    if (runtime_state != 0) return runtime_state == 1;
    runtime_state = -1;
    if (Py_IsInitialized()) return 0;
    if (PyImport_AppendInittab("_tunehub_v8", PyInit__tunehub_v8) != 0) return 0;

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.install_signal_handlers = 0;
    config.write_bytecode = 0;
    config.parse_argv = 0;
    char *argv[] = {""};
    PyStatus status = PyConfig_SetBytesArgv(&config, 1, argv);
    if (!PyStatus_Exception(status)) {
        status = PyConfig_SetBytesString(&config, &config.home, home);
    }
    if (!PyStatus_Exception(status)) {
        status = Py_InitializeFromConfig(&config);
    }
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return 0;

    runtime_state = 1;
    /* Leave the GIL available between calls; do not finalize on Activity exit. */
    PyEval_SaveThread();
    return 1;
}

/* Called with runtime_lock held. No paths, URL or exception contents logged. */
static int initialize_profiled(const char *home, int diagnostics) {
    const int cold = runtime_state == 0;
    const double start = monotonic_seconds();
    const int ready = initialize_python(home);
    if (diagnostics && cold) {
        __android_log_print(ANDROID_LOG_INFO, "TuneHubStartup",
            "ANDROID_STARTUP stage=python_init ms=%.3f ok=%d",
            (monotonic_seconds() - start) * 1000.0, ready);
    }
    return ready;
}

static const char smoke_code[] =
    "import sys, platform, ssl, hashlib, sqlite3, zlib, json\n"
    "payload = b'TuneHub Android CPython smoke'\n"
    "with sqlite3.connect(':memory:') as db:\n"
    "    assert db.execute('SELECT 42').fetchone() == (42,)\n"
    "db.close()\n"
    "assert zlib.decompress(zlib.compress(payload)) == payload\n"
    "calls = globals().get('calls', 0) + 1\n"
    "report = json.dumps({'ok': True, 'python': platform.python_version(),\n"
    "    'platform': sys.platform, 'machine': platform.machine(),\n"
    "    'openssl': ssl.OPENSSL_VERSION, 'sqlite': sqlite3.sqlite_version,\n"
    "    'zlib': zlib.ZLIB_RUNTIME_VERSION,\n"
    "    'sha256': hashlib.sha256(payload).hexdigest(), 'calls': calls},\n"
    "    ensure_ascii=True)\n";

static const char https_code[] =
    "import ssl, urllib.request, json, os\n"
    "try:\n"
    "    ctx = ssl.create_default_context()\n"
    "    count = ctx.cert_store_stats()['x509_ca']\n"
    "    required = ctx.verify_mode == ssl.CERT_REQUIRED\n"
    "    hostname = ctx.check_hostname\n"
    "    assert count > 0 and required and hostname\n"
    "    assert ssl.get_default_verify_paths().cafile == os.environ['SSL_CERT_FILE']\n"
    "    with urllib.request.urlopen('https://www.python.org/', context=ctx, timeout=15) as response:\n"
    "        status = response.status\n"
    "        response.read(1)\n"
    "    report = json.dumps({'ok': status == 200, 'status': status,\n"
    "        'default_ca_count': count, 'verify_required': required,\n"
    "        'verify_hostname': hostname}, ensure_ascii=True)\n"
    "except Exception as exc:\n"
    "    report = json.dumps({'ok': False, 'error': type(exc).__name__,\n"
    "        'reason': type(getattr(exc, 'reason', None)).__name__}, ensure_ascii=True)\n";

static jstring run_smoke(JNIEnv *env, jstring home, const char *code,
                         const char *module_name) {
    if (home == NULL) {
        return (*env)->NewStringUTF(env, "{\"ok\":false,\"error\":\"missing_home\"}");
    }
    const char *path = (*env)->GetStringUTFChars(env, home, NULL);
    if (path == NULL) return NULL; /* JVM exception pending */

    pthread_mutex_lock(&runtime_lock);
    int ready = initialize_profiled(path, 1);
    (*env)->ReleaseStringUTFChars(env, home, path);
    if (!ready) {
        pthread_mutex_unlock(&runtime_lock);
        return (*env)->NewStringUTF(env, "{\"ok\":false,\"error\":\"python_init_failed\"}");
    }

    const double smoke_start = monotonic_seconds();
    PyGILState_STATE gil = PyGILState_Ensure();
    PyObject *module = PyImport_AddModule(module_name);
    PyObject *globals = module ? PyModule_GetDict(module) : NULL;
    js_env = env;
    PyObject *result = globals ? PyRun_String(code, Py_file_input,
                                              globals, globals) : NULL;
    js_env = NULL;
    jstring response = NULL;
    if (result != NULL) {
        PyObject *report = PyDict_GetItemString(globals, "report");
        const char *json = report && PyUnicode_Check(report)
            ? PyUnicode_AsUTF8(report) : NULL;
        /* json.dumps(ensure_ascii=True) makes this safe for JNI NewStringUTF. */
        if (json != NULL) response = (*env)->NewStringUTF(env, json);
        Py_DECREF(result);
    }
    PyErr_Clear();
    PyGILState_Release(gil);
    pthread_mutex_unlock(&runtime_lock);
    if (strcmp(module_name, "_tunehub_android_smoke") == 0) {
        __android_log_print(ANDROID_LOG_INFO, "TuneHubStartup",
            "ANDROID_STARTUP stage=python_smoke_work ms=%.3f",
            (monotonic_seconds() - smoke_start) * 1000.0);
    }
    if (response == NULL && !(*env)->ExceptionCheck(env)) {
        response = (*env)->NewStringUTF(env, "{\"ok\":false,\"error\":\"python_smoke_failed\"}");
    }
    return response;
}

JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeSmoke(JNIEnv *env, jobject self,
                                               jstring home) {
    (void)self;
    return run_smoke(env, home, smoke_code, "_tunehub_android_smoke");
}

JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeHttpsSmoke(JNIEnv *env, jobject self,
                                                    jstring home) {
    (void)self;
    return run_smoke(env, home, https_code, "_tunehub_android_https_smoke");
}

static const char soundcloud_code[] =
    "import json, tunehub_soundcloud_smoke\n"
    "report = json.dumps(tunehub_soundcloud_smoke.run(), ensure_ascii=True)\n";

JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeSoundCloudSmoke(JNIEnv *env, jobject self,
                                                         jstring home) {
    (void)self;
    return run_smoke(env, home, soundcloud_code, "_tunehub_android_soundcloud_smoke");
}

static double monotonic_seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

/* Internal Python API only; the serial JNI worker owns this thread's env. */
static PyObject *python_v8_eval(PyObject *self, PyObject *args) {
    (void)self;
    PyObject *source = NULL;
    int timeout = 5000;
    if (!PyArg_ParseTuple(args, "U|i:eval", &source, &timeout)) return NULL;
    if (timeout < 1 || timeout > 30000) {
        PyErr_SetString(PyExc_ValueError, "timeout_ms must be 1..30000");
        return NULL;
    }
    Py_ssize_t size = 0;
    const char *code = PyUnicode_AsUTF8AndSize(source, &size);
    if (!code) return NULL;
    if (size > 8 * 1024 * 1024) {
        PyErr_SetString(PyExc_ValueError, "JavaScript input too large");
        return NULL;
    }
    JNIEnv *env = js_env;
    if (!env) {
        PyErr_SetString(PyExc_RuntimeError, "V8 unavailable");
        return NULL;
    }
    if ((*env)->PushLocalFrame(env, 8) < 0) {
        (*env)->ExceptionClear(env);
        return PyErr_NoMemory();
    }
    PyObject *result = NULL;
    jclass cls = (*env)->FindClass(env, "dev/tunehub/app/EmbeddedV8");
    if (!cls || (*env)->ExceptionCheck(env)) goto done;
    jmethodID method = (*env)->GetStaticMethodID(env, cls, "evaluate", "([BI)[B");
    if (!method || (*env)->ExceptionCheck(env)) goto done;
    jbyteArray input = (*env)->NewByteArray(env, (jsize)size);
    if (!input || (*env)->ExceptionCheck(env)) goto done;
    (*env)->SetByteArrayRegion(env, input, 0, (jsize)size, (const jbyte *)code);
    if ((*env)->ExceptionCheck(env)) goto done;
    jbyteArray output = (jbyteArray)(*env)->CallStaticObjectMethod(env, cls, method, input, (jint)timeout);
    if ((*env)->ExceptionCheck(env)) {
        jthrowable failure = (*env)->ExceptionOccurred(env);
        (*env)->ExceptionClear(env);
        jclass deadline = (*env)->FindClass(env, "com/caoccao/javet/exceptions/JavetTerminatedException");
        if (deadline && failure && (*env)->IsInstanceOf(env, failure, deadline)) {
            PyErr_SetString(PyExc_TimeoutError, "JavaScript deadline exceeded");
        }
        goto done;
    }
    if (!output) goto done;
    jsize length = (*env)->GetArrayLength(env, output);
    if (length > 4 * 1024 * 1024) {
        PyErr_SetString(PyExc_ValueError, "JavaScript output too large");
        goto done;
    }
    jbyte *bytes = (*env)->GetByteArrayElements(env, output, NULL);
    if (!bytes) goto done;
    result = PyUnicode_DecodeUTF8((const char *)bytes, (Py_ssize_t)length, "strict");
    (*env)->ReleaseByteArrayElements(env, output, bytes, JNI_ABORT);
done:
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    (*env)->PopLocalFrame(env, NULL);
    if (!result && !PyErr_Occurred()) PyErr_SetString(PyExc_RuntimeError, "V8 evaluation failed");
    return result;
}

static PyObject *python_v8_version(PyObject *self, PyObject *unused) {
    (void)self;
    (void)unused;
    return PyUnicode_FromString("6.0.2");
}

static PyMethodDef v8_methods[] = {
    {"eval", python_v8_eval, METH_VARARGS, "Evaluate synchronous JS returning a string."},
    {"version", python_v8_version, METH_NOARGS, "Return the pinned Javet adapter version."},
    {NULL, NULL, 0, NULL}
};
static struct PyModuleDef v8_module = {
    PyModuleDef_HEAD_INIT, .m_name = "_tunehub_v8", .m_size = -1, .m_methods = v8_methods
};
static PyObject *PyInit__tunehub_v8(void) { return PyModule_Create(&v8_module); }

static const char v8_smoke_code[] =
    "import json, tunehub_v8_smoke\n"
    "report = json.dumps(tunehub_v8_smoke.run(), ensure_ascii=True)\n";

JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeV8Smoke(JNIEnv *env, jobject self, jstring home) {
    (void)self;
    return run_smoke(env, home, v8_smoke_code, "_tunehub_android_v8_smoke");
}

/* Fixed metadata-only EJS smoke; no user-provided script or URL. */
static const char ejs_code[] =
    "import json, tunehub_ejs_smoke\n"
    "report = json.dumps(tunehub_ejs_smoke.run(), ensure_ascii=True)\n";

JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeEjsSmoke(JNIEnv *env, jobject self,
                                                jstring home) {
    (void)self;
    return run_smoke(env, home, ejs_code, "_tunehub_android_ejs_smoke");
}

/* The Kotlin store calls this once, before any engine package has been imported. */
JNIEXPORT jboolean JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeActivateEngine(
    JNIEnv *env, jobject self, jstring home, jstring root, jstring yt, jstring ejs) {
    (void)self;
    const char *home_path = (*env)->GetStringUTFChars(env, home, NULL);
    if (!home_path) return JNI_FALSE;
    const char *source = (*env)->GetStringUTFChars(env, root, NULL);
    const char *yt_version = source ? (*env)->GetStringUTFChars(env, yt, NULL) : NULL;
    const char *ejs_version = yt_version ? (*env)->GetStringUTFChars(env, ejs, NULL) : NULL;
    jboolean ok = JNI_FALSE;
    pthread_mutex_lock(&runtime_lock);
    if (ejs_version && runtime_state == 0 && initialize_python(home_path)) {
        PyGILState_STATE gil = PyGILState_Ensure();
        PyObject *module = PyImport_ImportModule("tunehub_embedded_extract");
        PyObject *fn = module ? PyObject_GetAttrString(module, "activate_verified_android_engine") : NULL;
        js_env = env;
        PyObject *result = fn ? PyObject_CallFunction(fn, "sss", source, yt_version, ejs_version) : NULL;
        js_env = NULL;
        if (result == Py_True) ok = JNI_TRUE;
        Py_XDECREF(result);
        Py_XDECREF(fn);
        Py_XDECREF(module);
        PyErr_Clear();
        PyGILState_Release(gil);
    }
    if (!ok) runtime_state = -1;
    pthread_mutex_unlock(&runtime_lock);
    if (ejs_version) (*env)->ReleaseStringUTFChars(env, ejs, ejs_version);
    if (yt_version) (*env)->ReleaseStringUTFChars(env, yt, yt_version);
    if (source) (*env)->ReleaseStringUTFChars(env, root, source);
    (*env)->ReleaseStringUTFChars(env, home, home_path);
    return ok;
}

JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeEngineDiagnostic(
    JNIEnv *env, jobject self, jstring home) {
    (void)self;
    return run_smoke(env, home,
        "import json, tunehub_embedded_extract\n"
        "report = json.dumps(tunehub_embedded_extract.android_engine_diagnostic(), ensure_ascii=True)\n",
        "_tunehub_modular_engine_smoke");
}

/* Production metadata-only adapter. No source code or credentials cross JNI. */
JNIEXPORT jstring JNICALL
Java_dev_tunehub_app_TuneHubPython_nativeExtract(JNIEnv *env, jobject self,
                                               jstring home, jstring url, jboolean diagnostics) {
    (void)self;
    const char *error = "engine_failed";
    jstring response = NULL;
    if (!home || !url || (*env)->GetStringLength(env, url) > 16384) {
        return (*env)->NewStringUTF(env, "{\"ok\":false,\"error\":\"unsupported_source\"}");
    }
    const char *path = (*env)->GetStringUTFChars(env, home, NULL);
    if (!path) return NULL;
    pthread_mutex_lock(&runtime_lock);
    int ready = initialize_profiled(path, diagnostics == JNI_TRUE);
    (*env)->ReleaseStringUTFChars(env, home, path);
    if (!ready) {
        error = "python_init_failed";
        goto unlock;
    }
    PyGILState_STATE gil = PyGILState_Ensure();
    /* JNI strings are UTF-16; both supported Android ABIs are little-endian. */
    jsize length = (*env)->GetStringLength(env, url);
    const jchar *chars = (*env)->GetStringChars(env, url, NULL);
    PyObject *arg = NULL;
    if (chars) {
        int order = -1;
        arg = PyUnicode_DecodeUTF16((const char *)chars,
                                   (Py_ssize_t)length * 2, "strict", &order);
        (*env)->ReleaseStringChars(env, url, chars);
    }
    PyObject *module = arg ? PyImport_ImportModule("tunehub_embedded_extract") : NULL;
    PyObject *fn = module ? PyObject_GetAttrString(module, "extract_json") : NULL;
    js_env = env;
    PyObject *report = fn ? PyObject_CallFunctionObjArgs(
        fn, arg, diagnostics == JNI_TRUE ? Py_True : Py_False, NULL) : NULL;
    js_env = NULL;
    if (report && PyUnicode_Check(report)) {
        Py_ssize_t size = 0;
        const char *json = PyUnicode_AsUTF8AndSize(report, &size);
        if (json && size > 16 * 1024 * 1024) {
            error = "output_limit";
        } else if (json && PyUnicode_IS_ASCII(report) &&
                   memchr(json, '\0', (size_t)size) == NULL) {
            response = (*env)->NewStringUTF(env, json);
        }
    }
    Py_XDECREF(report);
    Py_XDECREF(fn);
    Py_XDECREF(module);
    Py_XDECREF(arg);
    PyErr_Clear();
    PyGILState_Release(gil);
unlock:
    pthread_mutex_unlock(&runtime_lock);
    if (!response && !(*env)->ExceptionCheck(env)) {
        char fallback[128];
        snprintf(fallback, sizeof(fallback), "{\"ok\":false,\"error\":\"%s\"}", error);
        response = (*env)->NewStringUTF(env, fallback);
    }
    return response;
}
