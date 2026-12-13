package dev.tunehub.app

import java.io.IOException

/** Called under the engine store lock. A caller must reload before deriving a
 * mutation after an uncertain publication. */
internal class DurableEngineJournal<T>(
    initial: T,
    private val read: () -> ByteArray?,
    private val publish: (ByteArray) -> Unit,
    private val sync: () -> Unit,
    private val decode: (ByteArray) -> T,
) {
    private val empty = initial
    private var state = initial
    private var verifiedBytes: ByteArray? = null
    private var attempt: Attempt? = null
    private var opened = false

    private class Attempt(val proposed: ByteArray, var observed: Boolean = false)

    fun open(): T {
        check(!opened)
        val bytes = read()
        val loaded = bytes?.let(decode) ?: empty
        sync()
        verifyBytes(read(), bytes)
        opened = true
        return accept(loaded, bytes)
    }

    fun verified(): T {
        check(opened)
        val pending = attempt ?: return state
        val bytes = read()
        if (same(bytes, pending.proposed)) {
            pending.observed = true
        } else if (pending.observed || !same(bytes, verifiedBytes)) {
            throw IOException("Unexpected engine journal during recovery")
        }
        val loaded = bytes?.let(decode) ?: empty
        sync()
        val confirmed = read()
        if (same(confirmed, pending.proposed)) pending.observed = true
        verifyBytes(confirmed, bytes)
        return accept(loaded, bytes)
    }

    fun write(bytes: ByteArray): T {
        check(opened)
        // Recovering here would publish a mutation derived from stale state.
        if (attempt != null) throw IOException("Engine journal requires recovery")
        val loaded = decode(bytes)
        val pending = Attempt(bytes)
        attempt = pending
        publish(bytes)
        sync()
        val confirmed = read()
        if (same(confirmed, bytes)) pending.observed = true
        verifyBytes(confirmed, bytes)
        return accept(loaded, bytes)
    }

    private fun accept(value: T, bytes: ByteArray?): T {
        state = value
        verifiedBytes = bytes
        attempt = null
        return value
    }

    private fun verifyBytes(actual: ByteArray?, expected: ByteArray?) {
        if (!same(actual, expected)) throw IOException("Engine journal read-back mismatch")
    }

    private fun same(a: ByteArray?, b: ByteArray?) =
        if (a == null) b == null else b != null && a.contentEquals(b)
}
