package dev.tunehub.app

import android.content.Context
import android.os.SystemClock
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.net.URI
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.HttpsURLConnection

internal object ModularEngineUpdates {
    val worker = Executors.newSingleThreadExecutor()
    private const val RELEASE = "/blueboy-tm/tunehub/releases/download/engine-android-v8-standalone/"
    private val files = setOf(ModularEnginePackage.MANIFEST, ModularEnginePackage.SIGNATURE,
        ModularEnginePackage.ARCHIVE)
    private val releaseHosts = setOf("release-assets.githubusercontent.com", "objects.githubusercontent.com")

    private data class Offer(val raw: ByteArray, val sig: ByteArray, val approval: ModularEnginePackage.Manifest)
    @Volatile private var offer: Offer? = null
    @Volatile private var step: String? = null
    @Volatile private var failure: String? = null
    @Volatile private var received = 0L
    @Volatile private var connection: HttpsURLConnection? = null
    private val busy = AtomicBoolean()
    private val cancelled = AtomicBoolean()
    private val commitGate = Any()
    private val cancellationEpoch = AtomicLong()

    // Capture at channel submission, not when the serial worker starts.
    fun captureTicket(): Long = cancellationEpoch.get()

    fun status(context: Context): Map<String, Any?> {
        val available = offer?.approval
        return ModularEngineStore.get(context).status() + mapOf(
            "operation" to step, "updateFailure" to failure, "receivedBytes" to received,
            "updateVersion" to available?.ytDlp, "updateEjs" to available?.ejs,
            "downloadBytes" to available?.bytes,
        )
    }

    fun cancel() = synchronized(commitGate) {
        cancellationEpoch.incrementAndGet()
        if (step in setOf("checking", "downloading", "verifying")) {
            cancelled.set(true)
            connection?.disconnect()
        }
    }

    private fun checkCancelled() {
        if (cancelled.get()) throw EngineUpdateError("cancelled")
    }

    private fun guarded(start: String, ticket: Long = captureTicket(), action: () -> Unit) {
        ModularEnginePackage.requireEnabled()
        synchronized(commitGate) {
            if (ticket != cancellationEpoch.get()) throw EngineUpdateError("cancelled")
            if (!busy.compareAndSet(false, true)) throw EngineUpdateError("update_busy")
            cancelled.set(false)
            failure = null
            received = 0
            step = start
        }
        try {
            action()
        } catch (error: Exception) {
            val code = if (cancelled.get()) "cancelled" else (error as? EngineUpdateError)?.code ?: "update_failed"
            failure = code
            throw EngineUpdateError(code)
        } finally {
            connection?.disconnect()
            connection = null
            step = null
            busy.set(false)
        }
    }

    fun check(context: Context, ticket: Long = captureTicket()) = guarded("checking", ticket) {
        val store = ModularEngineStore.get(context)
        offer = null
        val raw = remote(ModularEnginePackage.MANIFEST) {
            ModularEnginePackage.read(it, ModularEnginePackage.MAX_MANIFEST)
        }
        val sig = remote(ModularEnginePackage.SIGNATURE) { ModularEnginePackage.read(it, 64) }
        checkCancelled()
        val approval = ModularEnginePackage.manifest(raw, sig)
        try {
            store.checkSequence(approval)
        } catch (error: EngineUpdateError) {
            if (error.code == "release_obsolete") return@guarded
            throw error
        }
        offer = Offer(raw, sig, approval)
    }

    fun install(context: Context, ticket: Long = captureTicket()) = guarded("downloading", ticket) {
        val selected = offer ?: throw EngineUpdateError("no_approved_update")
        val store = ModularEngineStore.get(context)
        stage(store, selected) { output ->
            remote(ModularEnginePackage.ARCHIVE) { input ->
                copy(input, output, selected.approval.bytes)
            }
        }
        offer = null
    }

    private fun stage(store: ModularEngineStore, selected: Offer, download: (File) -> Unit) {
        store.checkSequence(selected.approval)
        val stage = store.stage()
        try {
            val archive = File(stage, ModularEnginePackage.ARCHIVE)
            download(archive)
            checkCancelled()
            step = "verifying"
            for ((name, bytes) in mapOf(ModularEnginePackage.MANIFEST to selected.raw,
                ModularEnginePackage.SIGNATURE to selected.sig)) {
                FileOutputStream(File(stage, name)).use { it.write(bytes); it.fd.sync() }
            }
            ModularEnginePackage.validate(stage, selected.approval, extract = true, ::checkCancelled)
            synchronized(commitGate) {
                checkCancelled()
                step = "staged"
                store.publish(stage, selected.approval)
            }
        } finally {
            store.discard(stage)
        }
    }

    private fun copy(input: InputStream, destination: File, bytes: Int) {
        val buffer = ByteArray(64 * 1024)
        FileOutputStream(destination).use { output ->
            while (true) {
                checkCancelled()
                val count = input.read(buffer)
                if (count < 0) break
                received += count
                if (received > bytes) throw EngineUpdateError("size_limit")
                output.write(buffer, 0, count)
            }
            if (received != bytes.toLong()) throw EngineUpdateError("checksum_invalid")
            output.fd.sync()
        }
    }

    private fun <T> remote(name: String, use: (InputStream) -> T): T {
        check(name in files)
        val deadline = SystemClock.elapsedRealtime() + 35_000
        var uri = URI("https://github.com$RELEASE$name")
        repeat(5) {
            checkCancelled()
            val github = uri.host == "github.com" && uri.rawPath == RELEASE + name && uri.rawQuery == null
            val cdn = uri.host in releaseHosts && uri.rawPath.orEmpty().startsWith("/")
            if (uri.scheme != "https" || uri.port !in setOf(-1, 443) || uri.rawUserInfo != null ||
                uri.rawFragment != null || !(github || cdn)) throw EngineUpdateError("unapproved_source")
            val remaining = deadline - SystemClock.elapsedRealtime()
            if (remaining <= 0) throw EngineUpdateError("network_timeout")
            val https = URL(uri.toASCIIString()).openConnection() as HttpsURLConnection
            connection = https
            try {
                https.instanceFollowRedirects = false
                https.connectTimeout = minOf(remaining, 6_000L).toInt()
                https.readTimeout = minOf(remaining, 6_000L).toInt()
                https.setRequestProperty("User-Agent", "TuneHub-Engine")
                https.setRequestProperty("Accept-Encoding", "identity")
                when (https.responseCode) {
                    301, 302, 303, 307, 308 -> {
                        val location = https.getHeaderField("Location") ?: throw EngineUpdateError("unapproved_source")
                        uri = uri.resolve(location)
                    }
                    200 -> return https.inputStream.use { stream ->
                        use(object : InputStream() {
                            private fun checkDeadline() {
                                checkCancelled()
                                if (SystemClock.elapsedRealtime() >= deadline) throw EngineUpdateError("network_timeout")
                            }
                            override fun read(): Int {
                                checkDeadline()
                                return stream.read()
                            }
                            override fun read(b: ByteArray, off: Int, len: Int): Int {
                                checkDeadline()
                                return stream.read(b, off, len)
                            }
                        })
                    }
                    500, 502, 503, 504 -> throw EngineUpdateError(
                        if (https.getHeaderField("Retry-After") != null) "release_unavailable" else "network_transient"
                    )
                    else -> throw EngineUpdateError("release_unavailable")
                }
            } catch (_: java.net.SocketTimeoutException) {
                throw EngineUpdateError("network_timeout")
            } catch (_: java.net.UnknownHostException) {
                throw EngineUpdateError("network_transient")
            } catch (_: java.net.SocketException) {
                throw EngineUpdateError("network_transient")
            } finally {
                https.disconnect()
                connection = null
            }
        }
        throw EngineUpdateError("unapproved_source")
    }

    /** Only the explicit test APK can read an adb-populated external inbox. */
    fun installTestFixture(context: Context, interrupt: Boolean = false) = guarded("downloading") {
        if (BuildConfig.ENGINE_CHANNEL != "test") throw EngineUpdateError("distribution_disabled")
        val inbox = context.getExternalFilesDir("engine-test") ?: throw EngineUpdateError("storage_invalid")
        val raw = ModularEnginePackage.read(File(inbox, ModularEnginePackage.MANIFEST).inputStream(),
            ModularEnginePackage.MAX_MANIFEST)
        val sig = ModularEnginePackage.read(File(inbox, ModularEnginePackage.SIGNATURE).inputStream(), 64)
        val approval = ModularEnginePackage.manifest(raw, sig)
        stage(ModularEngineStore.get(context), Offer(raw, sig, approval)) { destination ->
            File(inbox, ModularEnginePackage.ARCHIVE).inputStream().use { input ->
                val source = if (!interrupt) input else object : InputStream() {
                    override fun read(): Int = throw UnsupportedOperationException()
                    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                        val count = input.read(buffer, offset, length)
                        cancel()
                        return count
                    }
                }
                copy(source, destination, approval.bytes)
            }
        }
    }
}
