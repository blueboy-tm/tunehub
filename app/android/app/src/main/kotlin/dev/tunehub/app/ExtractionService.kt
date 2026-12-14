package dev.tunehub.app

import android.app.Service
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import android.os.Process
import android.util.Log
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject

/**
 * Private same-UID process, not a security sandbox. Sole owner of Python,
 * V8, engine selection, downloads, activation and the durable journal.
 */
class ExtractionService : Service() {
    private val statusWorker = Executors.newSingleThreadExecutor()
    private val watchdog = ScheduledThreadPoolExecutor(1).apply {
        removeOnCancelPolicy = true
    }
    private val opened = CountDownLatch(1)
    private val admitted = AtomicInteger()
    private val nativeBusy = AtomicBoolean()
    private val startupFinished = AtomicBoolean()
    // Only the main service handler admits work or begins retirement.
    @Volatile private var retiring = false
    private val endpoint = Messenger(Handler(Looper.getMainLooper()) { message ->
        receive(message)
        true
    })
    private val debug: Boolean
        get() = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0

    override fun onCreate() {
        super.onCreate()
        ExtractionIpc.requireOwner(this)
        // Capture the cold-start selection before any update can stage a package.
        // Only the store-open barrier, not a slow JNI trial, blocks status/cancel.
        val deadline = Deadline()
        TuneHubPython.worker.execute {
            try {
                try {
                    ModularEngineStore.get(this).open()
                } finally {
                    opened.countDown()
                }
                try {
                    TuneHubPython.prepareSelectedEngine(this)
                } catch (_: Exception) {
                    // A failed trial retires this interpreter; status reports it.
                } catch (_: LinkageError) {
                    // Extraction returns a fixed error if native loading fails.
                }
            } finally {
                startupFinished.set(true)
                deadline.finish()
            }
        }
    }

    override fun onBind(intent: Intent): IBinder = endpoint.binder

    // No started service or secondary journal owner. End the interpreter when
    // the main application's last binding disappears, including UI process death.
    override fun onUnbind(intent: Intent?): Boolean {
        Process.killProcess(Process.myPid())
        return false
    }

    override fun onDestroy() {
        super.onDestroy()
        Process.killProcess(Process.myPid())
    }

    // Arm at admission, including time spent waiting for the startup task.
    private inner class Deadline {
        private val complete = AtomicBoolean()
        private val timer = watchdog.schedule({
            if (complete.compareAndSet(false, true)) {
                Log.w("TuneHubExtraction", "EXTRACTION_PROCESS_DEADLINE")
                Process.killProcess(Process.myPid())
            }
        }, ExtractionIpc.NATIVE_DEADLINE_MS, TimeUnit.MILLISECONDS)

        fun finish() {
            complete.set(true)
            timer.cancel(false)
        }
    }

    @Suppress("DEPRECATION")
    private fun receive(message: Message) {
        val data = message.data
        val pipe = data.getParcelable<ParcelFileDescriptor>("pipe") ?: return
        val domain = data.getString("domain")
        val method = data.getString("method")
        val url = data.getString("url")
        if (message.what != ExtractionIpc.REQUEST || message.sendingUid != Process.myUid()) {
            pipe.close()
            return
        }
        if (retiring) {
            reject(pipe, "update_busy")
            return
        }
        if (domain == "control" && method == "retire") {
            retire(pipe)
            return
        }
        val accepted = when (domain) {
            "extract" -> method == "extract" && url != null && url.isNotEmpty() &&
                url.toByteArray(Charsets.UTF_8).size <= 16384
            "update" -> method in ExtractionIpc.updates
            "control" -> method == "activationStatus"
            "smoke" -> debug && method in ExtractionIpc.smoke
            "fixture" -> BuildConfig.ENGINE_CHANNEL == "test" && method in ExtractionIpc.fixtures
            else -> false
        }
        if (!accepted || method == null) {
            reject(pipe, if (domain == "extract") "unsupported_source" else "engine_failed")
            return
        }
        val native = domain == "extract" || domain == "control" ||
            (domain == "smoke" && method !in setOf("processInfo", "largeReplySmoke")) ||
            (domain == "fixture" && method in setOf("probe", "deadline", "hold"))
        if (admitted.incrementAndGet() > ExtractionIpc.MAX_REQUESTS) {
            admitted.decrementAndGet()
            reject(pipe, "busy")
            return
        }
        if (native && !nativeBusy.compareAndSet(false, true)) {
            admitted.decrementAndGet()
            reject(pipe, "busy")
            return
        }
        val ticket = ModularEngineUpdates.captureTicket()
        val worker = when {
            native -> TuneHubPython.worker
            domain == "smoke" || (domain == "update" && method in setOf("status", "cancel")) -> statusWorker
            else -> ModularEngineUpdates.worker
        }
        val deadline = if (native) Deadline() else null
        worker.execute {
            var ownsNative = native
            fun releaseNative() {
                if (ownsNative) {
                    ownsNative = false
                    nativeBusy.set(false)
                }
            }
            try {
                    // The startup task owns store opening. Never access it from the UI process.
                    check(opened.await(ExtractionIpc.NATIVE_DEADLINE_MS, TimeUnit.MILLISECONDS))
                    val reply = when (domain) {
                        "extract" -> ExtractionIpc.Reply(ExtractionIpc.STRING, TuneHubPython.extract(this, url!!))
                        "update" -> update(method, ticket)
                        "control" -> activationStatus()
                        "smoke" -> smoke(method)
                        "fixture" -> fixture(method)
                        else -> error("invalid IPC domain")
                    }
                    // The interpreter has finished before the UI receives its reply.
                    releaseNative()
                    ExtractionIpc.send(pipe, reply.kind, reply.text)
            } catch (error: Exception) {
                releaseNative()
                val fallback = if (domain == "update" || domain == "fixture") "update_failed" else "engine_failed"
                val code = (error as? EngineUpdateError)?.code?.takeIf(ExtractionIpc.codePattern::matches) ?: fallback
                runCatching { ExtractionIpc.send(pipe, ExtractionIpc.ERROR, code) }
            } catch (_: LinkageError) {
                releaseNative()
                runCatching { ExtractionIpc.send(pipe, ExtractionIpc.ERROR, "engine_failed") }
            } finally {
                runCatching { pipe.close() }
                releaseNative()
                deadline?.finish()
                admitted.decrementAndGet()
            }
        }
    }

    /**
     * Retirement is allowed only after the durable mutation has returned and
     * all admitted work (including timed-out client calls) has drained.
     * Reject new commands until this PID actually exits. Never kill the UI.
     */
    private fun retire(pipe: ParcelFileDescriptor) {
        if (!startupFinished.get() || admitted.get() != 0) {
            reject(pipe, "update_busy")
            return
        }
        retiring = true
        statusWorker.execute {
            var exit = false
            try {
                val snapshot = ModularEngineUpdates.status(this)
                if (snapshot["enabled"] != true) throw EngineUpdateError("distribution_disabled")
                if (snapshot["operation"] != null) throw EngineUpdateError("update_busy")
                if (snapshot["restartRequired"] == true) {
                    exit = true
                    // The client waits for Binder death, not just this ACK.
                    ExtractionIpc.send(pipe, ExtractionIpc.STRING, "retiring")
                } else {
                    val reply = mapReply(snapshot)
                    retiring = false
                    ExtractionIpc.send(pipe, reply.kind, reply.text)
                }
            } catch (error: Exception) {
                if (!exit) retiring = false
                runCatching {
                    ExtractionIpc.send(pipe, ExtractionIpc.ERROR,
                        (error as? EngineUpdateError)?.code ?: "update_failed")
                }
            } finally {
                runCatching { pipe.close() }
                if (exit) Process.killProcess(Process.myPid())
                else retiring = false
            }
        }
    }

    // Serialized behind cold-start verification and the native activation probe.
    private fun activationStatus(): ExtractionIpc.Reply =
        mapReply(ModularEngineUpdates.status(this) + mapOf("workerPid" to Process.myPid()))

    private fun reject(pipe: ParcelFileDescriptor, code: String) {
        // Only a tiny fixed frame is written here; no input or error details.
        runCatching { ExtractionIpc.send(pipe, ExtractionIpc.ERROR, code) }
        runCatching { pipe.close() }
    }

    private fun update(method: String, ticket: Long): ExtractionIpc.Reply {
        when (method) {
            "check" -> ModularEngineUpdates.check(this, ticket)
            "install" -> ModularEngineUpdates.install(this, ticket)
            "reload" -> ModularEnginePackage.requireEnabled()
            "cancel" -> ModularEngineUpdates.cancel()
            "rollback", "restore" -> ModularEngineStore.get(this).queueRollback(method == "restore")
        }
        return mapReply(ModularEngineUpdates.status(this))
    }

    private fun smoke(method: String): ExtractionIpc.Reply {
        check(debug)
        val report = when (method) {
            "ejsSmoke" -> TuneHubPython.ejsSmoke(this)
            "v8Smoke" -> TuneHubPython.v8Smoke(this)
            "httpsSmoke" -> TuneHubPython.httpsSmoke(this)
            "soundcloudSmoke" -> TuneHubPython.soundcloudSmoke(this)
            "processInfo" -> JSONObject(mapOf("pid" to Process.myPid(),
                "process" to android.app.Application.getProcessName())).toString()
            // Synthetic payload, never media data. Exercises the >1 MiB Binder boundary.
            "largeReplySmoke" -> "x".repeat(2 * 1024 * 1024)
            else -> TuneHubPython.smoke(this)
        }
        return ExtractionIpc.Reply(ExtractionIpc.STRING, report)
    }

    private fun fixture(method: String): ExtractionIpc.Reply {
        check(BuildConfig.ENGINE_CHANNEL == "test")
        when (method) {
            "stage", "stageReload", "interrupt" -> ModularEngineUpdates.installTestFixture(this, method == "interrupt")
            "abandon" -> File(ModularEngineStore.get(this).stage(),
                ModularEnginePackage.ARCHIVE).writeText("interrupted fixture")
            "rollback", "restore", "rollbackReload", "restoreReload" ->
                ModularEngineStore.get(this).queueRollback(method == "restore" || method == "restoreReload")
            "probe" -> Log.i("TuneHubEngineFixture", TuneHubPython.engineDiagnostic(this))
            "hold" -> {
                Log.i("TuneHubEngineFixture", "HOLD_STARTED pid=" + Process.myPid())
                Thread.sleep(8_000L)
            }
            "deadline" -> {
                // Fixed test-only stall. Exercise the real production watchdog,
                // not an OOM, untrusted JS or an arbitrary requested duration.
                Thread.sleep(ExtractionIpc.NATIVE_DEADLINE_MS + 10_000)
                throw EngineUpdateError("engine_failed")
            }
            "terminate" -> {
                Log.i("TuneHubEngineFixture", "TERMINATING_WORKER pid=" + Process.myPid())
                Process.killProcess(Process.myPid())
                throw EngineUpdateError("engine_failed")
            }
        }
        return mapReply(ModularEngineUpdates.status(this) + ModularEngineStore.get(this).fixtureDirectoryCounts() + mapOf("workerPid" to Process.myPid()))
    }

    private fun mapReply(value: Map<String, Any?>): ExtractionIpc.Reply {
        val json = JSONObject()
        for ((key, item) in value) json.put(key, item ?: JSONObject.NULL)
        return ExtractionIpc.Reply(ExtractionIpc.MAP, json.toString())
    }
}
