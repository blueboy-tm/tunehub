package dev.tunehub.app

import android.content.Context
import android.system.Os
import android.system.OsConstants
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException

/**
 * Dedicated extraction process. The native worker pins the startup
 * selection from this singleton across Activity and FlutterEngine recreation.
 */
internal class ModularEngineStore private constructor(context: Context) {
    companion object {
        @Volatile private var instance: ModularEngineStore? = null

        fun get(context: Context): ModularEngineStore {
            ExtractionIpc.requireOwner(context)
            return instance ?: synchronized(this) {
                instance ?: ModularEngineStore(context.applicationContext).also { instance = it }
            }
        }
    }

    data class Candidate(val root: File, val manifest: ModularEnginePackage.Manifest)
    private data class Journal(
        val active: String? = null,
        val previous: String? = null,
        val pending: String? = null, // "bundled" explicitly requests fallback.
        val trial: String? = null,
        val sequence: Long = 0,
        val failure: String? = null,
    )

    private val root = File(context.noBackupFilesDir.canonicalFile, "tunehub-modular-engine")
    private val selectionFile = AtomicFile(File(root, "selection.json"))
    private val journal = DurableEngineJournal(
        Journal(), ::readSelection, ::publishSelection, { syncDirectory(root) },
        { parse(JSONObject(it.toString(Charsets.UTF_8))) },
    )
    private var opened = false
    private var writable = false
    private var selectedInProcess: String? = null
    private var state = Journal()
    private var runtimeAttempted = false
    private var loaded: ModularEnginePackage.Manifest? = null
    private var blocked = false
    private val stages = mutableSetOf<String>()
    private val stagePattern = Regex("\\.stage-[A-Za-z0-9_-]+\\.tmp")
    private val idPattern = ModularEnginePackage.digestPattern
    private val failures = setOf("activation_interrupted", "engine_initialization_failed",
        "integrity_invalid", "storage_invalid")

    private fun directory(file: File): Boolean =
        file.isDirectory && file.canonicalFile == file.absoluteFile && !ModularEnginePackage.isLink(file)

    @Synchronized
    fun open() {
        if (opened) return
        opened = true
        if (!ModularEnginePackage.allowed()) return
        try {
            if (!directory(root)) {
                if (!root.mkdir() || !directory(root)) throw EngineUpdateError("storage_invalid")
            }
            state = journal.open()
            writable = true
            if (state.trial != null) {
                val interrupted = state.trial
                val wasActive = interrupted == state.active
                write(state.copy(
                    active = if (wasActive) state.previous else state.active,
                    previous = if (wasActive) null else state.previous,
                    pending = state.pending.takeUnless { it == interrupted },
                    trial = null,
                    failure = "activation_interrupted",
                ))
            }
            // Capture before any channel can stage a package. A later install
            // still requires a native process restart even before Python starts.
            selectedInProcess = state.pending ?: state.active
            clean()
        } catch (_: Exception) {
            writable = false
            selectedInProcess = null
            state = Journal(failure = "storage_invalid")
        }
    }

    private fun readSelection(): ByteArray? {
        for (name in listOf("selection.json", "selection.json.new", "selection.json.bak")) {
            val file = File(root, name)
            if (ModularEnginePackage.isLink(file) || file.exists() && !file.isFile) {
                throw EngineUpdateError("storage_invalid")
            }
        }
        return try {
            selectionFile.openRead().use { ModularEnginePackage.read(it, 4096) }
        } catch (missing: FileNotFoundException) {
            if (selectionFile.baseFile.exists() || File(root, "selection.json.bak").exists()) throw missing
            null
        }
    }

    private fun publishSelection(bytes: ByteArray) {
        val output = selectionFile.startWrite()
        try {
            output.write(bytes)
            output.fd.sync()
        } catch (error: Exception) {
            selectionFile.failWrite(output)
            throw error
        }
        try {
            selectionFile.finishWrite(output)
        } catch (error: Exception) {
            // The rename may already have happened. Only recovery can resolve it.
            runCatching { output.close() }
            throw error
        }
    }

    private fun parse(value: JSONObject): Journal {
        fun string(key: String): String? = if (value.isNull(key)) null else value.get(key) as String
        fun id(key: String): String? = string(key)?.also {
            if (!idPattern.matches(it) && !(key == "pending" && it == "bundled")) {
                throw EngineUpdateError("storage_invalid")
            }
        }
        if (value.keys().asSequence().toSet() != setOf("schema", "active", "previous", "pending", "trial",
                "sequence", "failure") || value.get("schema") != 1) {
            throw EngineUpdateError("storage_invalid")
        }
        val sequence = value.get("sequence")
        if (sequence !is Number || (sequence !is Int && sequence !is Long) ||
            sequence.toLong() !in 0 until 9007199254740992L) throw EngineUpdateError("storage_invalid")
        val failure = string("failure")
        if (failure != null && failure !in failures) throw EngineUpdateError("storage_invalid")
        return Journal(id("active"), id("previous"), id("pending"), id("trial"), sequence.toLong(), failure)
    }

    private fun write(next: Journal) {
        val bytes = JSONObject().apply {
            put("schema", 1)
            put("active", next.active ?: JSONObject.NULL)
            put("previous", next.previous ?: JSONObject.NULL)
            put("pending", next.pending ?: JSONObject.NULL)
            put("trial", next.trial ?: JSONObject.NULL)
            put("sequence", next.sequence)
            put("failure", next.failure ?: JSONObject.NULL)
        }.toString().toByteArray()
        check(next.sequence >= state.sequence)
        state = journal.write(bytes)
    }

    private fun refreshJournal() {
        state = try {
            journal.verified()
        } catch (_: Exception) {
            throw EngineUpdateError("storage_invalid")
        }
    }

    private fun syncDirectory(dir: File) {
        if (!directory(dir)) throw EngineUpdateError("storage_invalid")
        val fd = Os.open(dir.path, OsConstants.O_RDONLY or OsConstants.O_CLOEXEC, 0)
        try { Os.fsync(fd) } finally { Os.close(fd) }
    }

    private fun requireWritable() {
        ModularEnginePackage.requireEnabled()
        open()
        if (!writable) throw EngineUpdateError("storage_invalid")
        refreshJournal()
    }

    @Synchronized
    fun checkSequence(approval: ModularEnginePackage.Manifest) {
        requireWritable()
        if (approval.sequence <= state.sequence) throw EngineUpdateError("release_obsolete")
    }

    @Synchronized
    fun shouldInitialize(): Boolean {
        open()
        return writable && selectedInProcess != null && !runtimeAttempted
    }

    @Synchronized
    fun stage(): File {
        requireWritable()
        val stage = File.createTempFile(".stage-", ".tmp", root)
        if (!stage.delete() || !stage.mkdir()) throw EngineUpdateError("storage_invalid")
        stages.add(stage.name)
        return stage
    }

    @Synchronized
    fun discard(stage: File) {
        if (stages.remove(stage.name) && stage.parentFile == root && stagePattern.matches(stage.name)) {
            remove(stage)
        }
    }

    @Synchronized
    fun publish(stage: File, approval: ModularEnginePackage.Manifest) {
        checkSequence(approval)
        if (stage.name !in stages || stage.parentFile != root || !directory(stage)) {
            throw EngineUpdateError("storage_invalid")
        }
        val destination = File(root, approval.id)
        if (destination.exists() || ModularEnginePackage.isLink(destination)) {
            // A process may have died after the rename but before journal commit.
            clean()
            if (destination.exists() || ModularEnginePackage.isLink(destination)) {
                throw EngineUpdateError("storage_invalid")
            }
        }
        // The prepared tree is off to the side until the journal records it.
        stage.walkBottomUp().filter { it.isDirectory }.forEach(::syncDirectory)
        Os.rename(stage.path, destination.path)
        syncDirectory(root)
        write(state.copy(pending = approval.id, sequence = approval.sequence, failure = null))
        clean()
    }

    @Synchronized
    fun queueRollback(bundled: Boolean) {
        requireWritable()
        val target = if (bundled) "bundled" else state.previous ?: throw EngineUpdateError("no_previous_engine")
        if (target != "bundled") candidate(target, verifyTree = true)
        write(state.copy(pending = target, failure = null))
        clean()
    }

    private fun candidate(id: String, verifyTree: Boolean): Candidate {
        val folder = File(root, id)
        if (!idPattern.matches(id) || !directory(folder)) throw EngineUpdateError("integrity_invalid")
        val approval = ModularEnginePackage.metadata(folder)
        if (approval.id != id || approval.sequence > state.sequence) throw EngineUpdateError("integrity_invalid")
        if (verifyTree) ModularEnginePackage.validate(folder, approval, extract = false)
        return Candidate(folder, approval)
    }

    @Synchronized
    fun beginRuntime(): Candidate? {
        open()
        if (runtimeAttempted) throw EngineUpdateError("runtime_already_initialized")
        runtimeAttempted = true
        if (!writable) return null
        refreshJournal()
        val selected = selectedInProcess ?: return null
        if (selected == "bundled") {
            if (state.pending == selected) {
                write(state.copy(active = null, previous = state.active ?: state.previous,
                    pending = null, failure = null))
                clean()
            }
            return null
        }
        var target = selected
        val attempt = try {
            candidate(target, verifyTree = true)
        } catch (_: Exception) {
            val wasActive = state.active == target
            val fallback = if (wasActive) state.previous else state.active
            write(state.copy(
                active = fallback,
                previous = if (wasActive) null else state.previous,
                pending = state.pending.takeUnless { it == target },
                failure = "integrity_invalid",
            ))
            if (fallback == null) return null
            target = fallback
            try {
                candidate(fallback, verifyTree = true)
            } catch (_: Exception) {
                write(state.copy(active = null, previous = null, failure = "integrity_invalid"))
                return null
            }
        }
        selectedInProcess = target
        write(state.copy(trial = target))
        return attempt
    }

    @Synchronized
    fun finishRuntime(candidate: Candidate, ok: Boolean) {
        val id = candidate.manifest.id
        if (!ok) blocked = true
        requireWritable()
        if (state.trial != id) throw EngineUpdateError("storage_invalid")
        val pending = state.pending.takeUnless { it == id }
        if (ok) {
            val previous = if (state.active == id) state.previous else state.active
            write(state.copy(active = id, previous = previous, pending = pending, trial = null,
                failure = state.failure))
            loaded = candidate.manifest
        } else {
            val wasActive = state.active == id
            write(state.copy(active = if (wasActive) state.previous else state.active,
                previous = if (wasActive) null else state.previous, pending = pending,
                trial = null, failure = "engine_initialization_failed"))
        }
        clean()
    }

    /** Failure before JNI can use the bundle. Failure after JNI retires this process. */
    @Synchronized
    fun storageFailedDuringStartup(importsAttempted: Boolean) {
        writable = false
        blocked = importsAttempted
        loaded = null
        state = state.copy(failure = "storage_invalid")
    }

    @Synchronized
    fun status(): Map<String, Any?> {
        open()
        val ready = writable && runCatching { refreshJournal() }.isSuccess
        val previous = state.previous?.takeIf { ready }
            ?.let { runCatching { candidate(it, false).manifest.ytDlp }.getOrNull() }
        val pending = state.pending?.takeIf { ready && it != "bundled" }
            ?.let { runCatching { candidate(it, false).manifest.ytDlp }.getOrNull() }
        val active = loaded
        return mapOf(
            "standalone" to (BuildConfig.ENGINE_CHANNEL != "store"),
            "enabled" to ready,
            "state" to when {
                blocked -> "rollback_required"
                writable && !ready -> "failed"
                state.trial != null || (selectedInProcess != null && !runtimeAttempted) -> "trial_activation"
                state.pending != null -> "pending_restart"
                state.failure != null -> "failed"
                active != null -> "active"
                else -> "bundled"
            },
            "activeYtDlp" to if (blocked) null else (active?.ytDlp ?: "2026.12.06"),
            "activeEjs" to if (blocked) null else (active?.ejs ?: "0.9.0"),
            "verifiedModular" to (active != null),
            "previous" to previous,
            "pending" to pending,
            "restartRequired" to (ready && state.pending != null || blocked),
            "canRestore" to (ready && (active != null || state.active != null || state.pending != null || blocked)),
            "failure" to if (writable && !ready) "storage_invalid" else state.failure,
        )
    }

    @Synchronized
    fun fixtureDirectoryCounts(): Map<String, Int> {
        check(BuildConfig.ENGINE_CHANNEL == "test")
        val dirs = root.listFiles().orEmpty().filter(::directory)
        return mapOf("packages" to dirs.count { idPattern.matches(it.name) },
            "staging" to dirs.count { stagePattern.matches(it.name) })
    }

    private fun clean() {
        requireWritable()
        val keep = setOf(state.active, state.previous, state.pending, state.trial, selectedInProcess, loaded?.id)
        root.listFiles().orEmpty().filter {
            it.name !in keep && it.name !in stages &&
                (idPattern.matches(it.name) || stagePattern.matches(it.name)) && directory(it)
        }.forEach(::remove)
    }

    private fun remove(file: File) {
        if (directory(file)) file.listFiles()?.forEach(::remove)
        file.delete()
    }
}
