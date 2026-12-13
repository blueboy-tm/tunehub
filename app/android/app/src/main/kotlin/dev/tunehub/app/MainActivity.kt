package dev.tunehub.app

import android.content.pm.ApplicationInfo
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    private var extractionChannel: MethodChannel? = null
    private var smokeChannel: MethodChannel? = null
    private var updateChannel: MethodChannel? = null

    companion object {
        private val updateStatusWorker = Executors.newSingleThreadExecutor()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val context = applicationContext
        val main = Handler(Looper.getMainLooper())
        // Opening the process-owned journal captures the cold-start selection.
        TuneHubPython.worker.execute {
            try {
                TuneHubPython.prepareSelectedEngine(context)
            } catch (_: Exception) {
                // The journal and extraction boundary expose the sanitized state.
            } catch (_: LinkageError) {
                // A broken bundle is reported by the extraction boundary.
            }
        }
        updateChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.tunehub/engine_updates")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    val method = call.method
                    if (method !in setOf("status", "check", "install", "cancel", "rollback", "restore")) {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                    val ticket = ModularEngineUpdates.captureTicket()
                    val executor = if (method == "status" || method == "cancel") updateStatusWorker else ModularEngineUpdates.worker
                    executor.execute {
                        try {
                            when (method) {
                                "check" -> ModularEngineUpdates.check(context, ticket)
                                "install" -> ModularEngineUpdates.install(context, ticket)
                                "cancel" -> ModularEngineUpdates.cancel()
                                "rollback", "restore" -> ModularEngineStore.get(context).queueRollback(method == "restore")
                            }
                            val snapshot = ModularEngineUpdates.status(context)
                            main.post { result.success(snapshot) }
                        } catch (error: Exception) {
                            val code = (error as? EngineUpdateError)?.code ?: "update_failed"
                            main.post { result.error(code, null, null) }
                        }
                    }
                }
            }
        extractionChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.tunehub/media_extraction",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "extract") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val url = (call.arguments as? Map<*, *>)?.get("url") as? String
                if (url == null || url.length > 16384) {
                    result.error("unsupported_source", null, null)
                    return@setMethodCallHandler
                }
                if (!TuneHubPython.extractionBusy.compareAndSet(false, true)) {
                    result.error("busy", null, null)
                    return@setMethodCallHandler
                }
                TuneHubPython.worker.execute {
                    try {
                        val report = TuneHubPython.extract(context, url)
                        main.post { result.success(report) }
                    } catch (error: Exception) {
                        val code = if (error is EngineUpdateError && error.code == "engine_initialization_failed")
                            "engine_initialization_failed" else "engine_failed"
                        main.post { result.error(code, null, null) }
                    } catch (_: LinkageError) {
                        main.post { result.error("engine_failed", null, null) }
                    } finally {
                        TuneHubPython.extractionBusy.set(false)
                    }
                }
            }
        }
        runEngineFixture(intent)
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        smokeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.tunehub/android_python_smoke",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method !in listOf("smoke", "httpsSmoke", "soundcloudSmoke", "quickjsSmoke", "pythonQuickjsSmoke", "ejsSmoke")) {
                    result.notImplemented()
                } else {
                    TuneHubPython.worker.execute {
                        try {
                            val report = when (call.method) {
                                "ejsSmoke" -> TuneHubPython.ejsSmoke(context)
                                "pythonQuickjsSmoke" -> TuneHubPython.pythonQuickjsSmoke(context)
                                "quickjsSmoke" -> TuneHubPython.quickjsSmoke()
                                "httpsSmoke" -> TuneHubPython.httpsSmoke(context)
                                "soundcloudSmoke" -> TuneHubPython.soundcloudSmoke(context)
                                else -> TuneHubPython.smoke(context)
                            }
                            main.post { result.success(report) }
                        } catch (error: Exception) {
                            main.post { result.error("python_failed", error.javaClass.simpleName, null) }
                        } catch (error: LinkageError) {
                            main.post { result.error("native_load_failed", error.javaClass.simpleName, null) }
                        }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        runEngineFixture(intent)
    }

    private fun runEngineFixture(intent: Intent?) {
        if (BuildConfig.ENGINE_CHANNEL != "test") return
        val action = intent?.getStringExtra("tunehubEngineFixture") ?: return
        intent.removeExtra("tunehubEngineFixture")
        val context = applicationContext
        // Test-only APK and inbox. Production installations have no fixture entry point.
        if (action !in setOf("stage", "interrupt", "abandon", "probe", "rollback", "restore", "status")) return
        val executor = if (action == "probe") TuneHubPython.worker else ModularEngineUpdates.worker
        executor.execute {
            try {
                when (action) {
                    "stage", "interrupt" -> ModularEngineUpdates.installTestFixture(context, action == "interrupt")
                    "abandon" -> java.io.File(ModularEngineStore.get(context).stage(),
                        ModularEnginePackage.ARCHIVE).writeText("interrupted fixture")
                    "rollback", "restore" -> ModularEngineStore.get(context).queueRollback(action == "restore")
                    "probe" -> Log.i("TuneHubEngineFixture", TuneHubPython.engineDiagnostic(context))
                }
                val snapshot = ModularEngineUpdates.status(context) + ModularEngineStore.get(context).fixtureDirectoryCounts()
                Log.i("TuneHubEngineFixture", "$action ${JSONObject(snapshot)}")
            } catch (error: Exception) {
                Log.i("TuneHubEngineFixture", "$action ${(error as? EngineUpdateError)?.code ?: "update_failed"}")
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        extractionChannel?.setMethodCallHandler(null)
        updateChannel?.setMethodCallHandler(null)
        extractionChannel = null
        updateChannel = null
        smokeChannel?.setMethodCallHandler(null)
        smokeChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
