package dev.tunehub.app

import android.content.Context
import android.content.pm.ApplicationInfo
import android.util.Log
import org.json.JSONObject
import android.os.Build
import android.os.SystemClock
import android.system.Os
import android.util.Base64
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipInputStream

/** Process-lifetime serial Python worker. All I/O and JNI run off the UI thread. */
internal object TuneHubPython {
    val worker = Executors.newSingleThreadExecutor()
    private var home: File? = null
    private var cleanedHomes = false
    private var retired = false
    // Shared across Activity/FlutterEngine recreation. Never queue a second extraction.
    val extractionBusy = AtomicBoolean(false)

    private external fun nativeExtract(home: String, url: String, diagnostics: Boolean): String
    private external fun nativeActivateEngine(home: String, root: String, yt: String, ejs: String): Boolean
    private external fun nativeEngineDiagnostic(home: String): String

    fun engineDiagnostic(context: Context): String =
        nativeEngineDiagnostic(runtimeHome(context).absolutePath)

    fun prepareSelectedEngine(context: Context) {
        if (ModularEngineStore.get(context).shouldInitialize()) runtimeHome(context)
    }

    fun extract(context: Context, url: String): String {
        val debug = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        val runtime = runtimeHome(context)
        val report = nativeExtract(runtime.absolutePath, url, debug)
        if (!cleanedHomes && !report.startsWith("{\"ok\":false,\"error\":\"python_init_failed\"") &&
            !report.startsWith("{\"ok\":false,\"error\":\"engine_failed\"")) {
            cleanObsoleteHomes(runtime)
        }
        // Successful payloads use compact JSON; do not parse or log them here.
        if (debug && !report.startsWith("{\"ok\":true,")) {
            try {
                val failure = JSONObject(report)
                val diagnostic = failure.optJSONObject("diagnostic")
                if (diagnostic != null) {
                    Log.i("TuneHubExtraction", "ANDROID_EXTRACTION_DIAG $diagnostic")
                } else {
                    Log.i("TuneHubExtraction", "ANDROID_EXTRACTION_DIAG stage=native_or_early_return")
                }
            } catch (_: Exception) {
                Log.i("TuneHubExtraction", "ANDROID_EXTRACTION_DIAG stage=invalid_native_response")
            }
        }
        return report
    }

    private const val MAX_UNPACKED_BYTES = 256L * 1024 * 1024
    private const val MAX_ENTRIES = 20000

    private external fun nativeEjsSmoke(home: String): String

    fun ejsSmoke(context: Context): String =
        nativeEjsSmoke(runtimeHome(context).absolutePath)

    private external fun nativePythonQuickjsSmoke(home: String): String

    fun pythonQuickjsSmoke(context: Context): String =
        nativePythonQuickjsSmoke(runtimeHome(context).absolutePath)

    private external fun nativeQuickjsSmoke(): String

    fun quickjsSmoke(): String {
        System.loadLibrary("tunehub_python")
        return nativeQuickjsSmoke()
    }

    private external fun nativeSmoke(home: String): String

    private external fun nativeHttpsSmoke(home: String): String

    private external fun nativeSoundCloudSmoke(home: String): String

    fun soundcloudSmoke(context: Context): String = nativeSoundCloudSmoke(runtimeHome(context).absolutePath)

    fun smoke(context: Context): String {
        val runtime = runtimeHome(context)
        val report = nativeSmoke(runtime.absolutePath)
        if (JSONObject(report).optBoolean("ok")) cleanObsoleteHomes(runtime)
        return report
    }

    fun httpsSmoke(context: Context): String = nativeHttpsSmoke(runtimeHome(context).absolutePath)

    private fun timing(debug: Boolean, stage: String, start: Long) {
        if (debug) {
            val elapsed = (SystemClock.elapsedRealtimeNanos() - start) / 1_000_000
            Log.i("TuneHubStartup", "ANDROID_STARTUP stage=$stage ms=$elapsed")
        }
    }

    private fun runtimeHome(context: Context): File {
        // Called only by worker; keep interpreter and assets for process lifetime.
        if (retired) throw EngineUpdateError("engine_initialization_failed")
        home?.let { return it }
        val debug = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        val start = SystemClock.elapsedRealtimeNanos()
        var step = start
        val runtime = prepare(context.applicationContext, debug)
        timing(debug, "prepare_total", step)
        step = SystemClock.elapsedRealtimeNanos()
        Os.setenv("TMPDIR", context.cacheDir.absolutePath, false)
        installSystemTrust(context.applicationContext)
        timing(debug, "system_trust", step)
        step = SystemClock.elapsedRealtimeNanos()
        System.loadLibrary("tunehub_python")
        timing(debug, "native_load", step)
        val store = ModularEngineStore.get(context)
        val candidate = try {
            store.beginRuntime()
        } catch (_: Exception) {
            store.storageFailedDuringStartup(importsAttempted = false)
            null
        }
        if (candidate != null) {
            // Once JNI has attempted imports, this process cannot fall back.
            retired = true
            val loaded = try {
                nativeActivateEngine(runtime.absolutePath, File(candidate.root, "payload").absolutePath,
                    candidate.manifest.ytDlp, candidate.manifest.ejs)
            } catch (_: LinkageError) {
                false
            }
            try {
                store.finishRuntime(candidate, loaded)
            } catch (_: Exception) {
                store.storageFailedDuringStartup(importsAttempted = true)
                throw EngineUpdateError("engine_initialization_failed")
            }
            if (!loaded) throw EngineUpdateError("engine_initialization_failed")
            retired = false
        }
        home = runtime
        timing(debug, "loader_total", start)
        return runtime
    }

    // App replacement stops the old Android process. The serial worker owns
    // this process's only runtime home and publishes it before pruning siblings.
    private fun cleanObsoleteHomes(active: File) {
        if (cleanedHomes) return
        cleanedHomes = true
        val ownedName = Regex("(arm64-v8a|x86_64)-[0-9a-f]{64}|\\.stage-[A-Za-z0-9_-]+\\.tmp")
        val parent = active.parentFile?.canonicalFile ?: return
        for (candidate in parent.listFiles().orEmpty()) {
            if (candidate.name == active.name || !ownedName.matches(candidate.name)) continue
            runCatching {
                if (candidate.canonicalFile == candidate.absoluteFile && candidate.isDirectory) {
                    deleteRuntimeTree(candidate)
                }
            }
        }
    }

    private fun deleteRuntimeTree(file: File) {
        // Never follow symlinks in an obsolete tree.
        if (file.canonicalFile == file.absoluteFile && file.isDirectory) {
            file.listFiles()?.forEach(::deleteRuntimeTree)
        }
        file.delete()
    }

    // Export active system roots through AndroidCAStore, not raw system files:
    // disabled system roots and user-installed CAs must not be reintroduced.
    private fun installSystemTrust(context: Context) {
        val store = KeyStore.getInstance("AndroidCAStore")
        store.load(null)
        val aliases = java.util.Collections.list(store.aliases()).sorted()
        val directory = File(context.noBackupFilesDir, "tunehub-trust")
        check(directory.isDirectory || directory.mkdirs())
        val empty = File(directory, "empty")
        check(empty.isDirectory || empty.mkdirs())
        check(empty.list()?.isEmpty() == true)
        val bundle = File(directory, "system-ca.pem")
        val stage = File.createTempFile("ca-", ".pem", directory)
        try {
            var count = 0
            stage.bufferedWriter(Charsets.US_ASCII).use { out ->
                for (alias in aliases) {
                    if (!alias.startsWith("system:")) continue
                    val cert = store.getCertificate(alias) as? X509Certificate ?: continue
                    out.appendLine("-----BEGIN CERTIFICATE-----")
                    for (line in Base64.encodeToString(cert.encoded, Base64.NO_WRAP).chunked(64)) {
                        out.appendLine(line)
                    }
                    out.appendLine("-----END CERTIFICATE-----")
                    count++
                }
            }
            check(count > 0) { "No active Android system CAs" }
            Os.rename(stage.absolutePath, bundle.absolutePath)
            Os.setenv("SSL_CERT_FILE", bundle.absolutePath, true)
            Os.setenv("SSL_CERT_DIR", empty.absolutePath, true)
        } finally {
            stage.delete()
        }
    }

    private fun prepare(context: Context, debug: Boolean): File {
        val lookupStart = SystemClock.elapsedRealtimeNanos()
        // Match the process architecture rather than blindly selecting the device's
        // preferred ABI (which can differ from the installed app's ABI).
        val abi = when (System.getProperty("os.arch")) {
            "aarch64", "arm64" -> "arm64-v8a"
            "x86_64", "amd64" -> "x86_64"
            else -> error("Unsupported Python process ABI")
        }
        check(abi in Build.SUPPORTED_ABIS)
        val asset = "python/$abi"
        val digest = context.assets.open("$asset/runtime.sha256").bufferedReader().use {
            it.readText().trim()
        }
        check(digest.matches(Regex("[0-9a-f]{64}")))
        val parent = File(context.noBackupFilesDir.canonicalFile, "tunehub-python")
        check((parent.isDirectory || parent.mkdirs()) && parent.canonicalFile == parent)
        val target = File(parent, "$abi-$digest")
        val marker = File(target, "runtime.sha256")
        val encodings = "lib/python3.14/encodings/__init__.py"
        val encodingModule = File(target, encodings)
        if (target.canonicalFile == target && marker.canonicalFile == marker &&
            marker.isFile && marker.length() <= 65 && marker.readText().trim() == digest &&
            encodingModule.canonicalFile == encodingModule && encodingModule.isFile) {
            timing(debug, "cache_hit", lookupStart)
            return target
        }
        timing(debug, "cache_miss", lookupStart)
        // An incomplete directory is never used. The staging tree is on the same
        // filesystem so rename publishes the fully verified runtime atomically.
        if (target.exists()) {
            deleteRuntimeTree(target)
            check(!target.exists())
        }
        val stage = File.createTempFile(".stage-", ".tmp", parent)
        check(stage.delete() && stage.mkdir())
        try {
            val archive = File(stage, "runtime.zip")
            val copyStart = SystemClock.elapsedRealtimeNanos()
            val actual = MessageDigest.getInstance("SHA-256")
            context.assets.open("$asset/runtime.zip").use { input ->
                archive.outputStream().use { output ->
                    val buffer = ByteArray(65536)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= MAX_UNPACKED_BYTES)
                        actual.update(buffer, 0, count)
                        output.write(buffer, 0, count)
                    }
                }
            }
            check(actual.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) } == digest)
            timing(debug, "asset_copy_verify", copyStart)
            val unpackStart = SystemClock.elapsedRealtimeNanos()
            val root = File(stage, "home")
            check(root.mkdir())
            unpack(archive, root)
            check(File(root, encodings).isFile)
            File(root, "runtime.sha256").writeText("$digest\n")
            check(root.renameTo(target))
            timing(debug, "asset_unpack_publish", unpackStart)
            return target
        } finally {
            stage.deleteRecursively()
        }
    }

    private fun unpack(archive: File, root: File) {
        val prefix = root.canonicalPath + File.separator
        var total = 0L
        var entries = 0
        val buffer = ByteArray(65536)
        ZipInputStream(archive.inputStream().buffered()).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                check(++entries <= MAX_ENTRIES)
                val output = File(root, entry.name).canonicalFile
                check(output.path.startsWith(prefix)) { "Invalid Python asset path" }
                if (entry.isDirectory) {
                    check(output.isDirectory || output.mkdirs())
                } else {
                    check(!output.exists())
                    val parent = output.parentFile!!
                    check(parent.isDirectory || parent.mkdirs())
                    output.outputStream().use { out ->
                        while (true) {
                            val count = zip.read(buffer)
                            if (count < 0) break
                            total += count
                            check(total <= MAX_UNPACKED_BYTES)
                            out.write(buffer, 0, count)
                        }
                    }
                }
                zip.closeEntry()
            }
        }
    }
}
