// :core — Kotlin/JVM twin of MochilaSyncCore (dev.mochila:sync-core). No Android dependencies: it runs in JVM unit
// tests and inside the apps. Behavior is pinned by the shared corpus in ../conformance, also run by `swift test`.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

base {
    archivesName.set("sync-core")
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

dependencies {
    testImplementation(libs.junit)
}

tasks.test {
    val conformanceDir = rootProject.projectDir.resolve("../conformance").canonicalFile
    systemProperty("mochila.sync.conformance.dir", conformanceDir.path)
    inputs.dir(conformanceDir).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("conformance")
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
