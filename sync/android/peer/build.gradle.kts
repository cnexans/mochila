// :peer — JVM twin of mochila-sync-peer: a fake-adapter peer for engine-level interop (owner: T4; make interop).
plugins {
    alias(libs.plugins.kotlin.jvm)
    application
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        allWarningsAsErrors.set(true)
    }
}

application {
    mainClass.set("dev.mochila.sync.peer.MainKt")
}

dependencies {
    implementation(project(":net"))
}
