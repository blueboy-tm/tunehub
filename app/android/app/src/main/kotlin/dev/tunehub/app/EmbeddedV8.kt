package dev.tunehub.app

import android.util.Log
import androidx.annotation.Keep
import com.caoccao.javet.interop.V8Host
import com.caoccao.javet.interop.V8Runtime
import com.caoccao.javet.interop.options.V8RuntimeOptions
import com.caoccao.javet.values.V8Value
import com.caoccao.javet.values.primitive.V8ValueString

/** Internal synchronous adapter. No host objects, Node APIs, or Flutter JS entry point. */
@Keep
internal object EmbeddedV8 {
    private const val VERSION = "6.0.2"
    private const val MAX_INPUT = 8 * 1024 * 1024
    private const val MAX_OUTPUT = 4 * 1024 * 1024

    // Set before V8Host initialization. This bounds the V8 heap, not total process
    // memory; fatal native OOM remains a release-blocking isolation concern.
    private val host by lazy {
        V8RuntimeOptions.V8_FLAGS.setMaxHeapSize(256)
            .setAllowNativesSyntax(false)
            .setExposeGC(false)
        V8Host.getV8Instance().also { check(it.javetVersion == VERSION) }
    }

    // EJS uses plain AST data. Preserve undefined, holes, and shared references;
    // reject unsupported object kinds instead of silently losing data via JSON.
    private val cloneShim = """
        if (typeof globalThis.structuredClone !== 'function') {
            globalThis.structuredClone = function(value) {
                const seen = new Map();
                function clone(x) {
                    if (x === null || typeof x !== 'object') {
                        if (typeof x === 'function' || typeof x === 'symbol')
                            throw new TypeError('Unsupported clone value');
                        return x;
                    }
                    if (seen.has(x)) return seen.get(x);
                    if (x instanceof RegExp) {
                        const out = new RegExp(x.source, x.flags);
                        seen.set(x, out);
                        return out;
                    }
                    if (x instanceof Date) {
                        const out = new Date(x.getTime());
                        seen.set(x, out);
                        return out;
                    }
                    const array = Array.isArray(x);
                    const proto = Object.getPrototypeOf(x);
                    if (!array && proto !== Object.prototype && proto !== null)
                        throw new TypeError('Unsupported clone object');
                    const out = array ? new Array(x.length) : {};
                    seen.set(x, out);
                    for (const key of Object.keys(x)) {
                        const descriptor = Object.getOwnPropertyDescriptor(x, key);
                        if (!descriptor || !('value' in descriptor))
                            throw new TypeError('Unsupported clone accessor');
                        Object.defineProperty(out, key, {
                            value: clone(descriptor.value),
                            enumerable: true, configurable: true, writable: true
                        });
                    }
                    return out;
                }
                return clone(value);
            };
        }
    """.trimIndent()

    @Keep
    @JvmStatic
    fun evaluate(source: ByteArray, timeoutMs: Int): ByteArray {
        require(source.size <= MAX_INPUT && timeoutMs in 1..30000)
        val started = System.nanoTime()
        val runtime: V8Runtime = host.createV8Runtime()
        val output = runtime.use {
            runtime.getGuard(timeoutMs.toLong(), false).use {
                runtime.getExecutor(cloneShim).executeVoid()
                runtime.getExecutor(source.toString(Charsets.UTF_8))
                    .execute<V8Value>().use { value ->
                        require(value is V8ValueString)
                        value.asString().toByteArray(Charsets.UTF_8)
                    }
            }
        }
        require(output.size <= MAX_OUTPUT)
        if (BuildConfig.DEBUG) {
            Log.i("TuneHubV8", "V8_EVAL elapsed_ms=${(System.nanoTime() - started) / 1_000_000}")
        }
        return output
    }
}
