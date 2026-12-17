// :app — Libreta for Android (Compose, Material 3). The network serves two consented things only: the one-time download
// of the handwriting model (docs/SPEC.md "Escritura a texto") and sync between the user's own devices on the local
// network («Mis dispositivos», package `sync`), off until the user turns it on.
// The library lives in the app's private storage (filesDir/libreta); notebooks travel as .libreta files, PDFs and
// images through the system pickers and the share sheet. See docs/SPEC.md and docs/ANDROID_NOTES.md ("App").
import com.android.build.api.variant.AndroidComponentsExtension

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "dev.libreta.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.libreta.app"
        // Android 14+ (docs/SPEC.md); the Kotlin core needs API 26+ (docs/ANDROID_NOTES.md).
        minSdk = 34
        targetSdk = 35
        versionCode = 2
        versionName = "0.2.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // The shared conformance corpus also runs on the device (ConformanceOnDeviceTest), and the .libreta written by the
    // Swift CLI for the cross-platform round trip (`make e2e-android` writes it into build/cli-fixture) ships with the
    // instrumented tests.
    sourceSets["androidTest"].assets.srcDir(rootProject.projectDir.resolve("../conformance"))
    // The device side of the sync e2e harness (sync/e2e/android, `make -C sync e2e`), shared by Libreta and Lienzo.
    sourceSets["androidTest"].java.srcDir(rootProject.projectDir.resolve("../../sync/e2e/android"))
    sourceSets["androidTest"].assets.srcDir(layout.buildDirectory.dir("cli-fixture"))
    // The list of corpus directories, so ConformanceOnDeviceTest notices one it does not run.
    sourceSets["androidTest"].assets.srcDir(layout.buildDirectory.dir("conformance-index"))

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }

    androidResources {
        // The MathJax bundle and the fonts are read as they are (no compression: fonts are memory-mapped).
        noCompress += listOf("ttf", "js")
    }
}

// Shared files of the repository packaged as app assets: the MathJax bundle (shared/mathjax, the same file Apple
// runs in JavaScriptCore) and the OFL fonts (shared/fonts).
abstract class SharedAssetsTask : DefaultTask() {
    @get:InputDirectory
    abstract val mathjax: DirectoryProperty

    @get:InputDirectory
    abstract val fonts: DirectoryProperty

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun copy() {
        val out = outputDir.get().asFile
        out.deleteRecursively()
        File(out, "mathjax").mkdirs()
        File(out, "fonts").mkdirs()
        mathjax.get().asFile.resolve("mathjax-tex-svg.js").copyTo(File(out, "mathjax/mathjax-tex-svg.js"))
        mathjax.get().asFile.resolve("VERSION").copyTo(File(out, "mathjax/VERSION"))
        // Licenses travel with what they cover (Apache-2.0 for MathJax, OFL-1.1 for the fonts).
        mathjax.get().asFile.resolve("LICENSE").copyTo(File(out, "mathjax/LICENSE"))
        fonts.get().asFile.listFiles { f -> f.name.endsWith(".ttf") || (f.name.startsWith("OFL-") && f.name.endsWith(".txt")) }!!
            .forEach { it.copyTo(File(out, "fonts/${it.name}")) }
    }
}

val conformanceIndex = tasks.register("libretaConformanceIndex") {
    val corpus = rootProject.layout.projectDirectory.dir("../conformance").asFile
    val out = layout.buildDirectory.file("conformance-index/conformance-dirs.txt")
    inputs.property("dirs", corpus.listFiles { f -> f.isDirectory }.orEmpty().map { it.name }.sorted().joinToString("\n"))
    outputs.file(out)
    doLast {
        val names = corpus.listFiles { f -> f.isDirectory }.orEmpty().map { it.name }.sorted()
        out.get().asFile.apply { parentFile.mkdirs() }.writeText(names.joinToString("\n", postfix = "\n"))
    }
}
tasks.matching { it.name.startsWith("merge") && it.name.endsWith("AndroidTestAssets") }.configureEach { dependsOn(conformanceIndex) }

val sharedAssets = tasks.register<SharedAssetsTask>("libretaSharedAssets") {
    mathjax.set(rootProject.layout.projectDirectory.dir("../shared/mathjax"))
    fonts.set(rootProject.layout.projectDirectory.dir("../shared/fonts"))
    outputDir.set(layout.buildDirectory.dir("generated/libreta-assets"))
}

extensions.getByType(AndroidComponentsExtension::class.java).onVariants { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(sharedAssets, SharedAssetsTask::outputDir)
}

dependencies {
    implementation(project(":core"))
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.kotlinx.coroutines.android)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material3.adaptive)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.compose.ui.tooling.preview)
    // Low-latency ink (front-buffered rendering) and motion prediction (docs/SPEC.md "Input").
    implementation(libs.androidx.graphics.core)
    implementation(libs.androidx.input.motionprediction)
    // MathJax runs in an isolated JavaScript sandbox (no network, no DOM).
    implementation(libs.androidx.javascriptengine)
    implementation(libs.androidx.concurrent.futures)
    // «Escritura a texto» (docs/SPEC.md): ML Kit Digital Ink, on device; its model is downloaded once after consent
    // (the app's only network access). ML Kit's usage logging is cut off: the manifest unregisters the transport
    // backend (CCT), so its events have nowhere to go and are dropped (NoNetworkTest checks it).
    implementation(libs.mlkit.digital.ink)
    // Sync between personal devices (docs/2026/12-15-sincronizacion-local, sync/CONTRACTS.md): the engine contracts and
    // FakeSyncService from sync/android (composite build). The UI lives in the app's `sync` package.
    implementation("dev.mochila:sync-core")
    // The real SyncController (dev.mochila:sync-net, shared with the other app): the Libreta adapter (:sync), JSSE TLS and pairing (sync-net), and NSD,
    // AndroidKeyStore, StatFs and ProcessLifecycleOwner (sync-android). Only the `sync` package uses them
    // (NetworkSourceTest); nothing runs before the user turns sync on.
    implementation(project(":sync"))
    implementation("dev.mochila:sync-net")
    implementation("dev.mochila:sync-android")
    // Pairing QR: drawn with ZXing core, scanned with CameraX and decoded with ZXing (THIRD_PARTY_NOTICES.md).
    implementation(libs.zxing.core)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    debugImplementation(libs.androidx.compose.ui.tooling)
    debugImplementation(libs.androidx.compose.ui.test.manifest)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)

    androidTestImplementation(testFixtures(project(":core")))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.core)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
}
