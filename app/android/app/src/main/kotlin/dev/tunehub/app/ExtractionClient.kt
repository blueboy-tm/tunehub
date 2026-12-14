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
            (domain == "fixture" && method in setOf("probe", "deadline"))
    }

    private val pending = linkedMapOf<Long, Pending>()

    fun prepare(context: Context) {
        check(Looper.myLooper() == Looper.getMainLooper())
        this.context = context.applicationContext
        ensureBound()
    }

    fun request(context: Context, domain: String, method: String, url: String? = null,
                complete: (Any?, String?) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        this.context = context.applicationContext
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
                // A stuck native call must not leave a reusable interpreter.
                // Unbinding the sole connection retires the service process.
                if (call.native) disconnect(call.id)
                else finish(call.id, null, "timeout")
            }
        }
        call.timeout = timeout
        main.postDelayed(timeout, timeoutMs)
        if (remote != null) dispatch(call) else ensureBound()
    }

    private fun ensureBound() {
        if (connection != null) return
        val app = context ?: return
        val binding = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, service: IBinder) {
                if (connection !== this) return
                remote = Messenger(service)
                for (call in pending.values.toList()) {
                    if (pending.containsKey(call.id)) dispatch(call)
                }
            }

            override fun onServiceDisconnected(name: ComponentName) {
                if (connection === this) disconnect()
            }

            override fun onBindingDied(name: ComponentName) {
                if (connection === this) disconnect()
            }

            override fun onNullBinding(name: ComponentName) {
                if (connection === this) disconnect()
            }
        }
        connection = binding
        try {
            if (!app.bindService(Intent(app, ExtractionService::class.java), binding,
                    Context.BIND_AUTO_CREATE)) disconnect()
        } catch (_: Exception) {
            disconnect()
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
            disconnect()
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
                    if (pending.containsKey(call.id)) disconnect()
                }
            } finally {
                runCatching { read.close() }
            }
        }
    }

    private fun finish(id: Long, value: Any?, error: String?) {
        val call = pending.remove(id) ?: return
        call.timeout?.let { main.removeCallbacks(it) }
        runCatching { call.pipe?.close() }
        call.complete(value, error)
    }

    private fun disconnect(timedOut: Long? = null) {
        val old = connection
        connection = null
        remote = null
        if (old != null) runCatching { context?.unbindService(old) }
        val calls = pending.values.toList()
        pending.clear()
        for (call in calls) {
            call.timeout?.let { main.removeCallbacks(it) }
            runCatching { call.pipe?.close() }
        }
        for (call in calls) {
            call.complete(null, if (call.id == timedOut) "timeout" else "engine_failed")
        }
    }
}
