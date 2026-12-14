package dev.tunehub.app

import android.content.pm.ApplicationInfo
import android.content.Intent
import android.os.Process
import android.util.Log
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/** UI process: never loads Python/V8 or opens the modular-engine journal. */
class MainActivity : AudioServiceActivity() {
    private var extractionChannel: MethodChannel? = null
    private var smokeChannel: MethodChannel? = null
    private var updateChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val context = applicationContext
        ExtractionClient.prepare(context)
        updateChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.tunehub/engine_updates")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method !in ExtractionIpc.updates) {
                        result.notImplemented()
                    } else {
                        ExtractionClient.request(context, "update", call.method) { value, error ->
                            if (error != null) result.error(error, null, null)
                            else result.success(value)
                        }
                    }
                }
            }
        extractionChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.tunehub/media_extraction")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method != "extract") {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                    val args = call.arguments as? Map<*, *>
                    val url = args?.get("url") as? String
                    if (url == null || url.isEmpty() || url.toByteArray(Charsets.UTF_8).size > 16384) {
                        result.error("unsupported_source", null, null)
                        return@setMethodCallHandler
                    }
                    if (args?.containsKey("cookieFile") == true) {
                        result.error("cookies_not_supported", null, null)
                        return@setMethodCallHandler
                    }
                    ExtractionClient.request(context, "extract", "extract", url) { value, error ->
                        if (error != null) result.error(error, null, null)
                        else result.success(value)
                    }
                }
            }
        runEngineFixture(intent)
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        smokeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.tunehub/android_python_smoke")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method == "mainProcessInfo") {
                        result.success(JSONObject(mapOf("pid" to Process.myPid())).toString())
                    } else if (call.method !in ExtractionIpc.smoke) {
                        result.notImplemented()
                    } else {
                        ExtractionClient.request(context, "smoke", call.method) { value, error ->
                            if (error != null) result.error(error, null, null)
                            else result.success(value)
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
        if (action !in ExtractionIpc.fixtures) return
        ExtractionClient.request(applicationContext, "fixture", action) { value, error ->
            if (error != null) {
                Log.i("TuneHubEngineFixture", "$action $error")
            } else {
                val snapshot = value as? Map<*, *> ?: emptyMap<Any?, Any?>()
                // Preserve null-valued fields in the existing fixture log contract.
                val json = JSONObject()
                for ((key, item) in snapshot) if (key is String) json.put(key, item ?: JSONObject.NULL)
                json.put("mainPid", Process.myPid())
                Log.i("TuneHubEngineFixture", "$action $json")
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        extractionChannel?.setMethodCallHandler(null)
        updateChannel?.setMethodCallHandler(null)
        smokeChannel?.setMethodCallHandler(null)
        extractionChannel = null
        updateChannel = null
        smokeChannel = null
        // The application-context binding intentionally survives Activity recreation.
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
