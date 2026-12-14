plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

dependencies {
    implementation("com.caoccao.javet:javet-v8-android:6.0.2")
    testImplementation("junit:junit:4.13.2")
}

// Capabilities and public trust anchors are fixed by the signed APK.
val engineChannel = providers.environmentVariable("TUNEHUB_ENGINE_CHANNEL").orElse("store").get()
val engineKeys = providers.environmentVariable("TUNEHUB_ENGINE_PUBLIC_KEYS").orElse("").get()
val engineRevoked = providers.environmentVariable("TUNEHUB_ENGINE_REVOKED").orElse("").get()
val engineMinSequence = providers.environmentVariable("TUNEHUB_ENGINE_MIN_SEQUENCE").orElse("1").get().toLong()
check(engineChannel in setOf("store", "standalone", "test"))
check(engineKeys.isEmpty() || engineKeys.split(",").all { it.matches(Regex("[A-Za-z0-9+/]{59}=")) })
check(engineRevoked.isEmpty() || engineRevoked.split(",").all { it.matches(Regex("[a-f0-9]{64}")) })
check(engineMinSequence in 1 until 9007199254740992L)
check(engineChannel != "test" || engineKeys.isNotEmpty())

android {
    namespace = "dev.tunehub.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    buildFeatures { buildConfig = true }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.tunehub.app"
        if (engineChannel == "test") applicationIdSuffix = ".enginetest"
        buildConfigField("String", "ENGINE_CHANNEL", "\"$engineChannel\"")
        buildConfigField("String", "ENGINE_KEYS", "\"$engineKeys\"")
        buildConfigField("String", "ENGINE_REVOKED", "\"$engineRevoked\"")
        buildConfigField("long", "ENGINE_MIN_SEQUENCE", "${engineMinSequence}L")
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(flutter.minSdkVersion, 29)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles("proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Generated sources follow the official CPython Android testbed pattern.
// The preparation and native compilation scripts run on the build host only.
val tuneHubPython = rootProject.file(".generated/python")
// Assets are not filtered by APK ABI splits. Select generated sources using
// Flutter's explicit target list; use one target per slim APK invocation.
val tuneHubPlatformToAbi = mapOf("android-arm64" to "arm64-v8a", "android-x64" to "x86_64")
val tuneHubTargets = project.findProperty("target-platform")?.toString()?.split(",")
// Keep IDE sync possible without a target; actual builds still require one.
val tuneHubAbis = (tuneHubTargets ?: tuneHubPlatformToAbi.keys.toList())
    .mapNotNull { tuneHubPlatformToAbi[it] }.distinct()
val verifyTuneHubPython = tasks.register("verifyTuneHubPython") {
    doLast {
        val targets = tuneHubTargets
        check(targets != null && targets.isNotEmpty() &&
            targets.all { it in tuneHubPlatformToAbi }) {
            "TuneHub Python supports only android-arm64 and android-x64. " +
                "Use build_android_split_apks.sh for slim release APKs."
        }
        for (abi in tuneHubAbis) {
            val prefix = tuneHubPython.resolve(abi)
            for (marker in listOf("bridge-protocol.txt", "bridge/bridge-protocol.txt")) {
                check(prefix.resolve(marker).takeIf { it.isFile }?.readText()?.trim() == "embedded-v8-v1") {
                    "Stale Android runtime for $abi; regenerate Python and rebuild the V8 bridge."
                }
            }
            for (relative in listOf(
                "jniLibs/libpython3.14.so", "jniLibs/libcrypto_python.so",
                "jniLibs/libssl_python.so", "jniLibs/libsqlite3_python.so",
                "bridge/libtunehub_python.so", "assets/python/$abi/runtime.zip",
                "assets/python/$abi/runtime.sha256",
            )) {
                check(prefix.resolve(relative).isFile) {
                    "Missing Python runtime: $abi/$relative. Run prepare_android_python.sh " +
                        "and build_android_python_bridge.sh from the repository root."
                }
            }
        }
    }
}

abstract class TuneHubPythonSources : Sync() {
    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty
}

androidComponents.onVariants { variant ->
    // Dependencies ship native libraries for ABIs that have no bundled Python.
    for (abi in listOf("armeabi-v7a", "arm64-v8a", "x86", "x86_64") - tuneHubAbis.toSet()) {
        variant.packaging.jniLibs.excludes.add("**/$abi/*.so")
    }
    val suffix = variant.name.replaceFirstChar { it.uppercase() }
    val native = tasks.register<TuneHubPythonSources>("generate${suffix}TuneHubPythonJni") {
        dependsOn(verifyTuneHubPython)
        into(outputDir)
        for (abi in tuneHubAbis) {
            into(abi) {
                from(tuneHubPython.resolve("$abi/jniLibs")) { include("*.so") }
                from(tuneHubPython.resolve("$abi/bridge")) { include("libtunehub_python.so") }
            }
        }
    }
    variant.sources.jniLibs!!.addGeneratedSourceDirectory(native, TuneHubPythonSources::outputDir)
    val assets = tasks.register<TuneHubPythonSources>("generate${suffix}TuneHubPythonAssets") {
        dependsOn(verifyTuneHubPython)
        into(outputDir)
        for (abi in tuneHubAbis) {
            from(tuneHubPython.resolve("$abi/assets"))
        }
    }
    variant.sources.assets!!.addGeneratedSourceDirectory(assets, TuneHubPythonSources::outputDir)
}
