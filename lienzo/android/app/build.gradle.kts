// :app — Lienzo for Android (Compose, Material 3). Stage 1: the library lives in the app's private storage
// and content arrives as .lienzo files, through the share sheet, or by sync between the user's own devices once the user
// turns it on («Dispositivos», package `sync`; no CLI/MCP on the device).
// See docs/SPEC-MOBILE.md and docs/MOBILE_NOTES.md ("Android").
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "dev.lienzo.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.lienzo.app"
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
    }

    // The shared conformance corpus runs on the device too (ConformanceOnDeviceTest): it ships as test assets,
    // next to src/androidTest/assets (the macOS CLI fixture written by `make android-fixture`).
    sourceSets["androidTest"].assets.srcDir(rootProject.projectDir.resolve("../conformance"))
    // The device side of the sync e2e harness (sync/e2e/android, `make -C sync e2e`), shared by Libreta and Lienzo.
    sourceSets["androidTest"].java.srcDir(rootProject.projectDir.resolve("../../sync/e2e/android"))

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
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
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.coil.compose)
    // SVG image cards (the cores accept SVG; the Mac stores .svg files as they are). TIFF has its own decoder (Tiff.kt).
    implementation(libs.coil.svg)
    // Sync between personal devices (docs/2026/12-15-sincronizacion-local, sync/CONTRACTS.md): the engine contracts and
    // FakeSyncService from sync/android (composite build). The UI lives in the app's `sync` package.
    implementation("dev.mochila:sync-core")
    // The real SyncController (dev.mochila:sync-net, shared with the other app): the Lienzo adapter (:sync), JSSE TLS and pairing (sync-net), and NSD,
    // AndroidKeyStore, StatFs and ProcessLifecycleOwner (sync-android). Nothing runs before the user turns sync on.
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

    androidTestImplementation(testFixtures(project(":core")))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.core)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
}
