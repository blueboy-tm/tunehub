package dev.tunehub.app

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import java.util.concurrent.Executors

/** Main-process IPC client, shared across Activity/FlutterEngine recreation. */
internal object ExtractionClient {
    private val main = Handler(Looper.getMainLooper())
    private val readers = Executors.newFixedThreadPool(ExtractionIpc.MAX_REQUESTS)
    private var context: Context? = null
    private var connection: ServiceConnection? = null
    private var remote: Messenger? = null
    private var sequence = 0L
    private var remoteBinder: IBinder? = null
    private var deathRecipient: IBinder.DeathRecipient? = null
    private var reload: Reload? = null

    private enum class ReloadPhase { DRAIN, RETIRE, ACTIVATE }
    private class Reload(
        val snapshot: Map<*, *>,
        val complete: (Any?, String?) -> Unit,
    ) {
        var phase = ReloadPhase.DRAIN
        var timeout: Runnable? = null
        var controlId: Long? = null
        var recovering = false
    }

    private class Pending(
        val id: Long,
        val domain: String,
        val method: String,
        val url: String?,
        val complete: (Any?, String?) -> Unit,
    ) {
        var pipe: ParcelFileDescriptor? = null
        var sent = false
        var timeout: Runnable? = null
        val native = domain == "extract" ||
            (domain == "smoke" && method !in setOf("processInfo", "largeReplySmoke")) ||
            (domain == "fixture" && method in setOf("probe", "deadline", "hold"))
    }

    private val pending = linkedMapOf<Long, Pending>()

    private fun duringReload(status: Reload): Map<*, *> =
        status.snapshot.entries.associate { it.key to it.value } +
            mapOf("operation" to "reloading", "restartRequired" to true)

    fun prepare(context: Context) {
        check(Looper.myLooper() == Looper.getMainLooper())
        this.context = context.applicationContext
        if (reload == null) ensureBound()
    }

    fun request(context: Context, domain: String, method: String, url: String? = null,
                complete: (Any?, String?) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        this.context = context.applicationContext
        val switching = reload
        if (switching != null && domain != "extract") {
            if (domain == "update" && method in setOf("status", "cancel")) {
                complete(duringReload(switching), null)
            } else {
                complete(null, "update_busy")
            }
            return
        }
        if (pending.size >= ExtractionIpc.MAX_REQUESTS) {
            complete(null, "busy")
            return
        }
        if (domain == "extract" && pending.values.any { it.domain == "extract" }) {
            complete(null, "busy")
            return
        }
        val call = Pending(++sequence, domain, method, url, complete)
        pending[call.id] = call
        val timeoutMs = when {
            call.native -> ExtractionIpc.NATIVE_CLIENT_MS
            domain == "update" && method in setOf("status", "cancel") -> ExtractionIpc.STATUS_CLIENT_MS
            domain == "smoke" -> ExtractionIpc.STATUS_CLIENT_MS
            else -> ExtractionIpc.UPDATE_CLIENT_MS
        }
        val timeout = Runnable {
            if (pending.containsKey(call.id)) {
                if (!call.sent) {
                    finish(call.id, null, "timeout")
                    return@Runnable
                }
                // A stuck native call must not leave a reusable interpreter.
                // Unbinding the sole connection retires the service process.
                if (call.native) disconnect(call.id)
                else finish(call.id, null, "timeout")
            }
        }
        call.timeout = timeout
        main.postDelayed(timeout, timeoutMs)
        if (reload == null) {
            if (remote != null) dispatch(call) else ensureBound()
        }
    }

    private fun ensureBound() {
        if (connection != null) return
        val app = context ?: return
        val binding = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, service: IBinder) {
                if (connection !== this || remoteBinder === service) return
                // A replacement connection can race the old DeathRecipient.
                if (remoteBinder != null && remoteBinder !== service) {
                    connectionLost()
                    if (connection !== this) return
                }
                remote = Messenger(service)
                remoteBinder = service
                val recipient = IBinder.DeathRecipient {
                    main.post {
                        if (remoteBinder === service) connectionLost()
                    }
                }
                deathRecipient = recipient
                try {
                    service.linkToDeath(recipient, 0)
                } catch (_: Exception) {
                    connectionLost()
                    return
                }
                val switching = reload
                if (switching != null) {
                    if (switching.phase == ReloadPhase.ACTIVATE) activationStatus(switching)
                    else pumpReload(switching)
                    return
                }
                for (call in pending.values.toList()) {
                    if (pending.containsKey(call.id)) dispatch(call)
                }
            }

            override fun onServiceDisconnected(name: ComponentName) {
                if (connection === this && remoteBinder != null) connectionLost()
            }

            override fun onBindingDied(name: ComponentName) {
                if (connection !== this) return
                val switching = reload
                val binder = remoteBinder
                when {
                    switching == null -> bindingFailed()
                    binder == null -> rebindAfterWorkerDeath(switching)
                    !binder.isBinderAlive -> connectionLost()
                    // DeathRecipient handles a process that has not exited yet.
                }
            }

            override fun onNullBinding(name: ComponentName) {
                if (connection === this) bindingFailed()
            }
        }
        connection = binding
        try {
            if (!app.bindService(Intent(app, ExtractionService::class.java), binding,
                    Context.BIND_AUTO_CREATE)) bindingFailed()
        } catch (_: Exception) {
            bindingFailed()
        }
    }

    private fun dispatch(call: Pending) {
        val target = remote ?: return
        if (call.sent) return
        call.sent = true
        val pair = try {
            ParcelFileDescriptor.createPipe()
        } catch (_: Exception) {
            finish(call.id, null, "engine_failed")
            return
        }
        val read = pair[0]
        val write = pair[1]
        call.pipe = read
        try {
            val message = Message.obtain(null, ExtractionIpc.REQUEST).apply {
                data = Bundle().apply {
                    putString("domain", call.domain)
                    putString("method", call.method)
                    if (call.url != null) putString("url", call.url)
                    putParcelable("pipe", write)
                }
            }
            // The remote Binder transaction duplicates the descriptor. The UI
            // process must close its writer or EOF cannot report worker death.
            target.send(message)
        } catch (_: Exception) {
            connectionLost()
            return
        } finally {
            runCatching { write.close() }
        }
        readers.execute {
            try {
                val reply = ExtractionIpc.read(read)
                val error = if (reply.kind == ExtractionIpc.ERROR) reply.text else null
                val value = if (error == null) reply.value() else null
                main.post { finish(call.id, value, error) }
            } catch (_: Exception) {
                // EOF/truncated frames can be caused by worker death. Never
                // automatically replay an extraction or an update mutation.
                main.post {
                    // Drop the failed binding before delivering the error. If the
                    // call already expired, its old reader must not affect a new binding.
                    if (pending.containsKey(call.id)) {
                        // Retirement ACK/EOF can race Binder death. Only death
                        // (or a dead Binder check) authorizes binding a new PID.
                        if (call.domain == "control" && call.method == "retire" &&
                            reload?.phase == ReloadPhase.RETIRE) {
                            if (remoteBinder?.isBinderAlive == false) connectionLost()
                        } else connectionLost()
                    }
                }
            } finally {
                runCatching { read.close() }
            }
        }
    }

    private fun remove(id: Long): Pending? {
        val call = pending.remove(id) ?: return null
        call.timeout?.let { main.removeCallbacks(it) }
        runCatching { call.pipe?.close() }
        return call
    }

    private fun finish(id: Long, value: Any?, error: String?) {
        val call = remove(id) ?: return
        val snapshot = value as? Map<*, *>
        val triggersReload =
            (call.domain == "update" && call.method in setOf("install", "rollback", "restore", "reload")) ||
                (call.domain == "fixture" && call.method in setOf("stageReload", "rollbackReload", "restoreReload"))
        if (reload == null && triggersReload && error == null && snapshot != null &&
            snapshot["enabled"] == true && snapshot["restartRequired"] == true) {
            beginReload(snapshot, call)
            return
        }
        call.complete(value, error)
        if (call.domain != "control") reload?.let(::pumpReload)
    }

    private fun beginReload(snapshot: Map<*, *>, call: Pending) {
        val switching = Reload(snapshot, call.complete)
        reload = switching
        // The total budget covers drain, service death, verification and one
        // bounded recovery. Never leave a permanently suspended request queue.
        val expiry = Runnable {
            if (reload === switching) failReload(switching, "timeout")
        }
        switching.timeout = expiry
        main.postDelayed(expiry, ExtractionIpc.RELOAD_CLIENT_MS)
        pumpReload(switching)
    }

    private fun pumpReload(switching: Reload) {
        if (reload !== switching || switching.phase != ReloadPhase.DRAIN) return
        // Drain previously dispatched requests. New extracts stay unsent and
        // retain their original caller deadline; status polling cannot starve us.
        if (pending.values.any { it.sent }) return
        if (remote == null) {
            switching.phase = ReloadPhase.ACTIVATE
            ensureBound()
            return
        }
        switching.phase = ReloadPhase.RETIRE
        control(switching, "retire") { value, error ->
            if (reload !== switching) return@control
            if (error == "update_busy") {
                switching.phase = ReloadPhase.DRAIN
                main.postDelayed({ pumpReload(switching) }, 100L)
            } else if (error != null) {
                // Explicit retirement refusal means no process exit is pending.
                switching.phase = ReloadPhase.DRAIN
                failReload(switching, error)
            } else if (value == "retiring") {
                // The old service will kill itself; keep the admission gate
                // closed until its Binder is dead.
                if (remoteBinder?.isBinderAlive == false) connectionLost()
            } else if (value is Map<*, *> && value["restartRequired"] != true) {
                finishReload(switching, value)
            } else {
                failReload(switching, "update_failed")
            }
        }
    }

    private fun control(switching: Reload, method: String, complete: (Any?, String?) -> Unit) {
        val call = Pending(++sequence, "control", method, null, complete)
        switching.controlId = call.id
        pending[call.id] = call
        dispatch(call)
    }

    private fun activationStatus(switching: Reload) {
        control(switching, "activationStatus") { value, error ->
            if (reload !== switching) return@control
            val snapshot = value as? Map<*, *>
            if (error != null || snapshot == null) {
                failReload(switching, error ?: "update_failed")
            } else if (snapshot["state"] == "trial_activation") {
                failReload(switching, "engine_initialization_failed")
            } else if (snapshot["state"] == "rollback_required" &&
                snapshot["restartRequired"] == true && !switching.recovering) {
                // Failed candidate import retired the interpreter. Its journal
                // has already recorded the fallback; start it once, not a loop.
                switching.recovering = true
                switching.phase = ReloadPhase.DRAIN
                pumpReload(switching)
            } else {
                finishReload(switching, snapshot)
            }
        }
    }

    private fun finishReload(switching: Reload, value: Map<*, *>) {
        if (reload !== switching) return
        switching.timeout?.let { main.removeCallbacks(it) }
        reload = null
        try {
            switching.complete(value, null)
        } finally {
            resumeQueued()
        }
    }

    private fun resumeQueued() {
        if (reload != null) return
        if (remote == null) ensureBound()
        else for (call in pending.values.toList()) {
            if (pending.containsKey(call.id) && !call.sent) dispatch(call)
        }
    }

    private fun failReload(switching: Reload, error: String) {
        if (reload !== switching) return
        switching.timeout?.let { main.removeCallbacks(it) }
        switching.controlId?.let { remove(it) }
        reload = null
        if (switching.phase == ReloadPhase.DRAIN) {
            // Never cancel an already admitted extraction merely because reload
            // could not drain in time. The verified change remains pending.
            switching.complete(null, error)
            resumeQueued()
        } else {
            // An ambiguous retirement/activation may still be in progress.
            // Retire the binding rather than reuse the possibly blocked worker.
            disconnect()
            switching.complete(null, error)
        }
    }

    private fun clearRemote() {
        val binder = remoteBinder
        val recipient = deathRecipient
        remote = null
        remoteBinder = null
        deathRecipient = null
        if (binder != null && recipient != null) runCatching { binder.unlinkToDeath(recipient, 0) }
    }

    private fun clearBinding() {
        val old = connection
        connection = null
        clearRemote()
        if (old != null) runCatching { context?.unbindService(old) }
    }

    private fun bindingFailed() {
        val switching = reload
        if (switching == null) disconnect()
        else {
            switching.phase = ReloadPhase.ACTIVATE
            failReload(switching, "engine_failed")
        }
    }

    private fun connectionLost() {
        val switching = reload
        if (switching == null) {
            disconnect()
            return
        }
        // A ServiceConnection callback can arrive before DeathRecipient.
        val binder = remoteBinder ?: return
        if (binder.isBinderAlive) {
            if (switching.phase != ReloadPhase.RETIRE) failReload(switching, "engine_failed")
            return
        }
        rebindAfterWorkerDeath(switching)
    }

    private fun rebindAfterWorkerDeath(switching: Reload) {
        switching.controlId?.let { remove(it) }
        // Some Android builds decline to restart a dead bound service.
        // Issue a fresh bind only after death and discard old callbacks.
        clearBinding()
        if (switching.phase == ReloadPhase.ACTIVATE) {
            if (switching.recovering) {
                failReload(switching, "engine_initialization_failed")
                return
            }
            switching.recovering = true
        }
        // Preserve only calls that were never dispatched; never replay a
        // sent extraction or an update mutation following a disconnect.
        val lost = pending.values.filter { it.sent }.mapNotNull { remove(it.id) }
        switching.phase = ReloadPhase.ACTIVATE
        for (call in lost) call.complete(null, "engine_failed")
        ensureBound()
    }

    private fun disconnect(timedOut: Long? = null) {
        val switching = reload
        if (switching != null) {
            // A sent native deadline still retires the stuck worker. During
            // DRAIN fail the specific caller and let the service watchdog own
            // native termination instead of unbinding an active update.
            if (switching.phase == ReloadPhase.DRAIN && timedOut != null) {
                finish(timedOut, null, "timeout")
            } else if (remoteBinder?.isBinderAlive == false) connectionLost()
            else failReload(switching, "timeout")
            return
        }
        clearBinding()
        val calls = pending.keys.toList().mapNotNull { remove(it) }
        for (call in calls) {
            call.complete(null, if (call.id == timedOut) "timeout" else "engine_failed")
        }
    }
}
