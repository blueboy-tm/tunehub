package dev.tunehub.app

import android.content.pm.ApplicationInfo
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var extractionChannel: MethodChannel? = null
    private var smokeChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val context = applicationContext
        val main = Handler(Looper.getMainLooper())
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
                    } catch (_: Exception) {
                        main.post { result.error("engine_failed", null, null) }
                    } catch (_: LinkageError) {
                        main.post { result.error("engine_failed", null, null) }
                    } finally {
                        TuneHubPython.extractionBusy.set(false)
                    }
                }
            }
        }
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

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        extractionChannel?.setMethodCallHandler(null)
        extractionChannel = null
        smokeChannel?.setMethodCallHandler(null)
        smokeChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
