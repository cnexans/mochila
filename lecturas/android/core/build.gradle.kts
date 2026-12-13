// :core — Kotlin/JVM port of LecturasCore (docs/CORE_API.md, docs/ANDROID_NOTES.md), package dev.lecturas.core. No
// Android dependencies: the whole conformance corpus runs in JVM unit tests and the same code runs inside the app.
// LibretaCore's Kotlin port (dev.libreta:core) comes from ../../libreta/android through the composite build of
// settings.gradle.kts; its internals that Lecturas reuses are opted into with @LibretaInternalApi (Libreta SPEC A0).
plugins {
    alias(libs.plugins.kotlin.jvm)
    `java-test-fixtures`
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        optIn.add("dev.libreta.core.LibretaInternalApi")
    }
}

dependencies {
    api("dev.libreta:core")

    testFixturesImplementation(libs.junit)
    testImplementation(libs.junit)
}

tasks.test {
    // The conformance corpus lives at the repository root (../conformance), shared with the Swift tests.
    val conformanceDir = rootProject.projectDir.resolve("../conformance").canonicalFile
    systemProperty("lecturas.conformance.dir", conformanceDir.path)
    inputs.dir(conformanceDir).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("conformance")
    // Swift CLI used by the cross-check tests (built by `make conformance-kotlin`); skipped when absent.
    System.getenv("LECTURAS_CLI")?.takeIf { it.isNotEmpty() && file(it).isFile }?.let {
        systemProperty("lecturas.cli", it)
        inputs.file(it).withPropertyName("lecturasCli")
    }
    // Nothing may fall back to a real library: LECTURAS_HOME and LIBRETA_HOME point at throwaway directories.
    environment("LECTURAS_HOME", temporaryDir.resolve("home").path)
    environment("LIBRETA_HOME", temporaryDir.resolve("libreta-home").path)
    maxHeapSize = "2g"
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
