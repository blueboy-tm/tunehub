package dev.tunehub.app

import android.app.Application
import android.content.Context
import android.os.ParcelFileDescriptor
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import org.json.JSONObject

/** Small control messages over Binder; bounded ephemeral payloads over a pipe. */
internal object ExtractionIpc {
    const val REQUEST = 1
    const val MAX_PAYLOAD = 16 * 1024 * 1024
    const val MAX_REQUESTS = 12
    const val NATIVE_DEADLINE_MS = 50_000L
    const val NATIVE_CLIENT_MS = 57_000L
    const val UPDATE_CLIENT_MS = 130_000L
    const val STATUS_CLIENT_MS = 15_000L
    const val RELOAD_CLIENT_MS = 120_000L
    const val RELOAD_DRAIN_MS = 60_000L
    const val STRING = 1
    const val MAP = 2
    const val ERROR = 3

    val updates = setOf("status", "check", "install", "cancel", "rollback", "restore", "reload")
    val smoke = setOf("smoke", "httpsSmoke", "soundcloudSmoke", "v8Smoke", "ejsSmoke",
        "processInfo", "largeReplySmoke")
    val fixtures = setOf("stage", "interrupt", "abandon", "probe", "rollback", "restore", "status", "terminate", "deadline", "stageReload", "rollbackReload", "restoreReload")
    val codePattern = Regex("[a-z][a-z0-9_]{0,63}")

    fun requireOwner(context: Context) {
        check(Application.getProcessName() == context.packageName + ":extraction")
    }

    data class Reply(val kind: Int, val text: String) {
        fun value(): Any = when (kind) {
            STRING -> text
            MAP -> {
                val json = JSONObject(text)
                json.keys().asSequence().associateWith { key ->
                    val value = json.get(key)
                    when {
                        value == JSONObject.NULL -> null
                        value is String || value is Boolean || value is Int || value is Long -> value
                        else -> throw IOException("invalid IPC map")
                    }
                }
            }
            else -> throw IOException("invalid IPC response")
        }
    }

    fun send(fd: ParcelFileDescriptor, kind: Int, text: String) {
        ParcelFileDescriptor.AutoCloseOutputStream(fd).use { writeFrame(it, kind, text) }
    }

    internal fun writeFrame(stream: OutputStream, kind: Int, text: String) {
        val output = DataOutputStream(stream)
        require(kind in STRING..ERROR)
        run {
            var bytes = text.toByteArray(Charsets.UTF_8)
            var type = kind
            if (bytes.size > MAX_PAYLOAD) {
                type = ERROR
                bytes = "output_limit".toByteArray(Charsets.UTF_8)
            }
            output.writeByte(type)
            output.writeInt(bytes.size)
            output.write(bytes)
            output.flush()
        }
    }

    fun read(fd: ParcelFileDescriptor): Reply {
        return ParcelFileDescriptor.AutoCloseInputStream(fd).use { readFrame(it) }
    }

    internal fun readFrame(stream: InputStream): Reply {
        val input = DataInputStream(stream)
        run {
            val type = input.readUnsignedByte()
            val length = input.readInt()
            if (type !in STRING..ERROR || length !in 0..MAX_PAYLOAD ||
                (type == ERROR && length > 64) || (type == MAP && length > 65536)) {
                throw IOException("invalid IPC frame")
            }
            val bytes = ByteArray(length)
            input.readFully(bytes)
            val text = Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
            if (type == ERROR && !codePattern.matches(text)) throw IOException("invalid IPC error")
            return Reply(type, text)
        }
    }
}
