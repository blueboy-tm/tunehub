package dev.tunehub.app

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Base64
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.Locale
import java.util.zip.CRC32
import java.util.zip.ZipFile

internal class EngineUpdateError(val code: String) : Exception(code)

internal object ModularEnginePackage {
    const val ARCHIVE = "engine.zip"
    const val MANIFEST = "engine-manifest.json"
    const val SIGNATURE = "engine-manifest.sig"
    const val MAX_MANIFEST = 16 * 1024
    const val MAX_ARCHIVE = 16 * 1024 * 1024
    private const val MAX_MEMBER = 4 * 1024 * 1024
    private const val MAX_EXPANDED = 64 * 1024 * 1024
    private const val MAX_ENTRIES = 4096
    private const val FILE_MODE = 33188L // regular 0644
    val digestPattern = Regex("[a-f0-9]{64}")
    private val versionPattern = Regex("[0-9]{1,4}(\\.[0-9]{1,4}){2,3}")
    private val segment = Regex("[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}")
    private val spkiPrefix = byteArrayOf(0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0)
    private val revoked = BuildConfig.ENGINE_REVOKED.split(",").toSet()

    data class Manifest(
        val id: String, val archiveDigest: String, val bytes: Int, val sequence: Long,
        val ytDlp: String, val ejs: String,
    )

    private external fun nativeVerifyEd25519(key: ByteArray, message: ByteArray, signature: ByteArray): Boolean
    private external fun nativeSha3(message: ByteArray): ByteArray?

    fun allowed() = BuildConfig.ENGINE_KEYS.isNotEmpty() &&
        BuildConfig.ENGINE_CHANNEL in setOf("standalone", "test")

    fun requireEnabled() = requireEngine(allowed(), "distribution_disabled")

    fun requireEngine(valid: Boolean, code: String = "archive_invalid") {
        if (!valid) throw EngineUpdateError(code)
    }

    private fun ByteArray.hex() = joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 0xff) }
    fun sha(data: ByteArray) = MessageDigest.getInstance("SHA-256").digest(data).hex()

    fun read(source: InputStream, limit: Int): ByteArray = source.use { input ->
        val result = ByteArrayOutputStream(minOf(limit, 8192))
        val buffer = ByteArray(8192)
        while (true) {
            val count = input.read(buffer, 0, minOf(buffer.size, limit + 1 - result.size()))
            if (count == -1) break
            requireEngine(result.size() + count <= limit, "size_limit")
            result.write(buffer, 0, count)
        }
        result.toByteArray()
    }

    fun isLink(file: File): Boolean = try {
        OsConstants.S_ISLNK(Os.lstat(file.path).st_mode)
    } catch (error: ErrnoException) {
        if (error.errno != OsConstants.ENOENT) throw error
        false
    }

    private fun regular(file: File): Boolean =
        file.isFile && !isLink(file) && file.canonicalFile == file.absoluteFile

    private fun jsonKeys(json: JSONObject, vararg keys: String) =
        requireEngine(json.keys().asSequence().toSet() == keys.toSet(), "manifest_invalid")

    // Parse only this schema's printable ASCII strings, integer numbers and
    // objects. Re-encoding pins the exact host format and rejects duplicate keys.
    private fun canonical(value: Any): String = when (value) {
        is JSONObject -> value.keys().asSequence().sorted().joinToString(",", "{", "}") {
            canonical(it) + ":" + canonical(value.get(it))
        }
        is String -> {
            requireEngine(value.all { it in ' '..'~' }, "manifest_invalid")
            "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
        }
        is Int, is Long -> value.toString()
        else -> throw EngineUpdateError("manifest_invalid")
    }

    private fun JSONObject.string(key: String): String = opt(key) as? String
        ?: throw EngineUpdateError("manifest_invalid")
    private fun JSONObject.integer(key: String): Long = when (val value = opt(key)) {
        is Int -> value.toLong()
        is Long -> value
        else -> throw EngineUpdateError("manifest_invalid")
    }

    fun manifest(raw: ByteArray, signature: ByteArray): Manifest {
        requireEnabled()
        requireEngine(raw.size <= MAX_MANIFEST && signature.size == 64, "signature_invalid")
        System.loadLibrary("tunehub_python")
        val trusted = BuildConfig.ENGINE_KEYS.split(",").any { encoded ->
            runCatching {
                val der = Base64.decode(encoded, Base64.DEFAULT)
                if (der.size != 44 || !der.copyOfRange(0, 12).contentEquals(spkiPrefix)) return@runCatching false
                nativeVerifyEd25519(der.copyOfRange(12, der.size), raw, signature)
            }.getOrDefault(false)
        }
        requireEngine(trusted, "signature_invalid")
        val data = try { JSONObject(raw.toString(Charsets.US_ASCII)) }
            catch (_: Exception) { throw EngineUpdateError("manifest_invalid") }
        requireEngine((canonical(data) + "\n").toByteArray().contentEquals(raw), "manifest_invalid")
        jsonKeys(data, "kind", "schema", "channel", "sequence", "components", "runtime", "payload", "upstream")
        requireEngine(data.string("kind") == "tunehub.modular-engine" && data.integer("schema") == 1L &&
            data.string("channel") == "android-v8-standalone", "manifest_invalid")
        val sequence = data.integer("sequence")
        val id = sha(raw)
        requireEngine(sequence in BuildConfig.ENGINE_MIN_SEQUENCE until 9007199254740992L && id !in revoked,
            "release_revoked")
        val runtime = data.optJSONObject("runtime") ?: throw EngineUpdateError("manifest_invalid")
        requireEngine(runtime.keys().asSequence().toSet() == setOf("python", "javet", "bridge_protocol"), "runtime_incompatible")
        requireEngine(runtime.string("python") == "3.14.10" && runtime.string("javet") == "6.0.2" &&
            runtime.string("bridge_protocol") == "embedded-v8-v1", "runtime_incompatible")
        val components = data.optJSONObject("components") ?: throw EngineUpdateError("manifest_invalid")
        jsonKeys(components, "yt_dlp", "ejs")
        val yt = components.string("yt_dlp")
        val ejs = components.string("ejs")
        requireEngine(versionPattern.matches(yt) && versionPattern.matches(ejs), "manifest_invalid")
        val upstream = data.optJSONObject("upstream") ?: throw EngineUpdateError("manifest_invalid")
        jsonKeys(upstream, "yt_dlp", "ejs")
        for ((name, url) in mapOf(
            "yt_dlp" to "https://github.com/yt-dlp/yt-dlp/releases/download/$yt/yt-dlp.tar.gz",
            "ejs" to "https://github.com/yt-dlp/ejs/releases/download/$ejs/yt_dlp_ejs-$ejs-py3-none-any.whl",
        )) {
            val source = upstream.optJSONObject(name) ?: throw EngineUpdateError("manifest_invalid")
            jsonKeys(source, "sha256", "url")
            requireEngine(source.string("url") == url && digestPattern.matches(source.string("sha256")), "manifest_invalid")
        }
        val payload = data.optJSONObject("payload") ?: throw EngineUpdateError("manifest_invalid")
        jsonKeys(payload, "bytes", "file", "sha256")
        val bytes = payload.integer("bytes")
        val digest = payload.string("sha256")
        requireEngine(payload.string("file") == ARCHIVE && bytes in 1..MAX_ARCHIVE.toLong() &&
            digestPattern.matches(digest), "manifest_invalid")
        requireEngine(digest !in revoked, "release_revoked")
        return Manifest(id, digest, bytes.toInt(), sequence, yt, ejs)
    }

    fun metadata(root: File): Manifest {
        val raw = File(root, MANIFEST)
        val sig = File(root, SIGNATURE)
        requireEngine(regular(raw) && regular(sig))
        return manifest(read(raw.inputStream(), MAX_MANIFEST), read(sig.inputStream(), 64))
    }

    private fun paths(name: String, ejs: String, seen: MutableMap<String, Pair<String, Boolean>>) {
        val pieces = name.split('/')
        requireEngine(name.length <= 240 && pieces.size in 2..20 &&
            pieces.all { segment.matches(it) && !it.endsWith('.') })
        val relative = pieces.drop(1).joinToString("/")
        val allowed = when (pieces.first()) {
            "yt_dlp", "yt_dlp_ejs" -> name.substringAfterLast('.', "") in setOf("py", "js", "md")
            "yt_dlp_ejs-$ejs.dist-info" -> relative in setOf("METADATA", "RECORD", "WHEEL", "licenses/LICENSE")
            "licenses" -> relative in setOf("LICENSE", "THIRD_PARTY_LICENSES.txt")
            else -> false
        }
        requireEngine(allowed)
        for (i in 1..pieces.size) {
            val path = pieces.take(i).joinToString("/")
            val key = path.lowercase(Locale.ROOT)
            val entry = path to (i == pieces.size)
            val previous = seen.putIfAbsent(key, entry)
            requireEngine(previous == null || (previous == entry && !entry.second))
        }
    }

    private data class Entry(val name: String, val size: Int, val crc: Long)

    /** Validate central and local headers before the platform ZIP reader sees them. */
    private fun entries(bytes: ByteArray, ejs: String): List<Entry> {
        val zip = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        fun u16(at: Int) = zip.getShort(at).toInt() and 0xffff
        fun u32(at: Int) = zip.getInt(at).toLong() and 0xffffffffL
        val end = bytes.size - 22
        requireEngine(end >= 0 && u32(end) == 0x06054b50L)
        val count = u16(end + 10)
        val central = u32(end + 16)
        requireEngine(u16(end + 4) == 0 && u16(end + 6) == 0 && u16(end + 8) == count &&
            count in 1..MAX_ENTRIES && u16(end + 20) == 0 && central + u32(end + 12) == end.toLong())
        val result = mutableListOf<Entry>()
        val seen = mutableMapOf<String, Pair<String, Boolean>>()
        var at = central.toInt()
        var local = 0L
        var total = 0L
        repeat(count) {
            requireEngine(at + 46 <= end && u32(at) == 0x02014b50L)
            val length = u16(at + 28)
            val method = u16(at + 10)
            val size = u32(at + 24)
            val compressed = u32(at + 20)
            val crc = u32(at + 16)
            requireEngine(length in 1..240 && at + 46 + length <= end && u16(at + 8) == 0 &&
                u16(at + 4) shr 8 == 3 && u32(at + 38) == FILE_MODE shl 16 &&
                u16(at + 30) == 0 && u16(at + 32) == 0 && u16(at + 34) == 0 &&
                method in setOf(0, 8) && (method != 0 || size == compressed) &&
                size <= MAX_MEMBER && total + size <= MAX_EXPANDED && u32(at + 42) == local &&
                local + 30 + length + compressed <= central)
            val name = String(bytes, at + 46, length, Charsets.US_ASCII)
            paths(name, ejs, seen)
            val offset = local.toInt()
            requireEngine(u32(offset) == 0x04034b50L && u16(offset + 6) == 0 &&
                u16(offset + 8) == method && u32(offset + 14) == crc &&
                u32(offset + 18) == compressed && u32(offset + 22) == size &&
                u16(offset + 26) == length && u16(offset + 28) == 0 &&
                String(bytes, offset + 30, length, Charsets.US_ASCII) == name)
            result.add(Entry(name, size.toInt(), crc))
            total += size
            local += 30 + length + compressed
            at += 46 + length
        }
        requireEngine(at == end && local == central)
        return result
    }

    /** The signed ZIP authenticates the entire extracted tree on every cold start. */
    fun validate(root: File, manifest: Manifest, extract: Boolean, cancelled: () -> Unit = {}) {
        requireEnabled()
        val archive = File(root, ARCHIVE)
        val tree = File(root, "payload")
        requireEngine(regular(archive) && archive.length() == manifest.bytes.toLong(), "checksum_invalid")
        val content = read(archive.inputStream(), manifest.bytes)
        requireEngine(sha(content) == manifest.archiveDigest, "checksum_invalid")
        val entries = entries(content, manifest.ejs)
        val names = entries.mapTo(mutableSetOf()) { it.name }
        if (extract) requireEngine(tree.mkdir())
        requireEngine(tree.isDirectory && tree.canonicalFile == tree.absoluteFile)
        ZipFile(archive).use { zip ->
            for (entry in entries) {
                cancelled()
                val member = zip.getEntry(entry.name) ?: throw EngineUpdateError("archive_invalid")
                val bytes = read(zip.getInputStream(member), entry.size)
                val crc = CRC32().apply { update(bytes) }
                requireEngine(bytes.size == entry.size && crc.value == entry.crc)
                val file = File(tree, entry.name)
                if (extract) {
                    requireEngine(file.parentFile!!.let { it.isDirectory || it.mkdirs() })
                    file.outputStream().use { it.write(bytes); it.fd.sync() }
                } else {
                    requireEngine(regular(file) && file.length() == bytes.size.toLong() &&
                        read(file.inputStream(), entry.size).contentEquals(bytes), "integrity_invalid")
                }
            }
        }
        if (!extract) {
            val dirs = mutableSetOf("")
            for (name in names) {
                val parts = name.split('/')
                for (i in 1 until parts.size) dirs.add(parts.take(i).joinToString("/"))
            }
            for (file in tree.walkTopDown().onEnter { it.canonicalFile == it.absoluteFile }) {
                val name = file.relativeTo(tree).invariantSeparatorsPath
                requireEngine(file.canonicalFile == file.absoluteFile &&
                    (if (file.isDirectory) name in dirs else regular(file) && name in names), "integrity_invalid")
            }
        }
        validateComponents(tree, manifest, names)
    }

    private fun validateComponents(tree: File, manifest: Manifest, names: Set<String>) {
        val dist = "yt_dlp_ejs-${manifest.ejs}.dist-info"
        val base = "yt_dlp/extractor/youtube/jsc/_builtin"
        val needed = setOf("yt_dlp/__init__.py", "yt_dlp_ejs/__init__.py", "licenses/LICENSE",
            "$dist/licenses/LICENSE", "$dist/METADATA", "yt_dlp/version.py", "yt_dlp_ejs/_version.py",
            "$base/vendor/_info.py", "$base/ejs.py",
            "yt_dlp/globals.py", "yt_dlp/utils/_jsruntime.py",
            "yt_dlp/extractor/youtube/jsc/provider.py", "yt_dlp/extractor/youtube/jsc/_registry.py",
            "yt_dlp/extractor/youtube/pot/_provider.py",
            "yt_dlp_ejs/yt/solver/core.min.js", "yt_dlp_ejs/yt/solver/lib.min.js")
        requireEngine(names.containsAll(needed), "components_incompatible")
        fun text(name: String) = File(tree, name).readText()
        fun assignment(name: String, source: String) = Regex("(?m)^$name *= *['\"]([0-9.]+)['\"]\\s*$")
            .findAll(source).map { it.groupValues[1] }.toList().singleOrNull()
        requireEngine(assignment("__version__", text("yt_dlp/version.py")) == manifest.ytDlp &&
            assignment("(?:__version__\\s*=\\s*)?version", text("yt_dlp_ejs/_version.py")) == manifest.ejs &&
            Regex("(?m)^Version: ([0-9.]+)\\r?$").findAll(text("$dist/METADATA"))
                .map { it.groupValues[1] }.toList() == listOf(manifest.ejs),
            "components_incompatible")
        val vendor = text("$base/vendor/_info.py")
        requireEngine(assignment("VERSION", vendor)?.split('.')?.take(2) == manifest.ejs.split('.').take(2) &&
            text("$base/ejs.py").contains("def _run_js_runtime("), "components_incompatible")
        for (part in listOf("core", "lib")) {
            val hash = Regex("['\"]yt\\.solver\\.$part\\.min\\.js['\"]:\\s*['\"]([a-f0-9]{128})['\"]")
                .findAll(vendor).map { it.groupValues[1] }.toList().singleOrNull()
            val script = text("yt_dlp_ejs/yt/solver/$part.min.js").replace("\r\n", "\n").replace("\r", "\n")
            requireEngine(hash != null && hash == nativeSha3(script.toByteArray())?.hex(), "components_incompatible")
        }
    }
}
