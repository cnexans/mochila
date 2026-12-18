// :android — the Android side of MochilaSync (dev.mochila:sync-android): NsdManager discovery, AndroidKeyStore identity,
// StatFs free space and ProcessLifecycleOwner/ConnectivityManager hooks for the lifecycle engine. Consumed by the Libreta
// and Lienzo apps only (never by Lecturas). Permissions are declared by the apps, not here.
plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
}

base {
    archivesName.set("sync-android")
}

android {
    namespace = "dev.mochila.sync.android"
    compileSdk = 35

    defaultConfig {
        minSdk = 34
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        allWarningsAsErrors.set(true)
    }
}

dependencies {
    api(project(":core"))
    implementation(project(":net"))
    implementation(libs.androidx.lifecycle.process)
    testImplementation(libs.junit)
}
