// :core — Kotlin/JVM port of LibretaCore (docs/CORE_API.md). No Android dependencies: it runs in JVM unit tests and
// inside the app. SQLite comes from androidx.sqlite's bundled driver (the same engine on the JVM and on Android, with
// FTS5). Behavior is pinned by the shared corpus in ../conformance (src/testFixtures: ConformanceRunner, shared with
// the app's instrumented tests).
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
        // A0 (Libreta SPEC «Core additions for Lecturas»): internals exposed to Lecturas behind an opt-in.
        optIn.add("dev.libreta.core.LibretaInternalApi")
        optIn.add("dev.libreta.core.LibretaSyncApi")
    }
}

dependencies {
    api(libs.androidx.sqlite)
    implementation(libs.androidx.sqlite.bundled)

    testFixturesImplementation(libs.junit)
    testImplementation(libs.junit)
}

tasks.test {
    // The conformance corpus lives at the repository root (../conformance), shared with the Swift tests.
    val conformanceDir = rootProject.projectDir.resolve("../conformance").canonicalFile
    systemProperty("libreta.conformance.dir", conformanceDir.path)
    inputs.dir(conformanceDir).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("conformance")
    // math.* runs the shared MathJax bundle's output cached in src/test/resources/mathjax-cache.json (the JVM has no
    // JavaScript engine); LIBRETA_MATHJAX_RECORD=1 refreshes it through Node.js (CachedMathEngine).
    systemProperty("libreta.mathjax.cache", file("src/test/resources/mathjax-cache.json").path)
    System.getenv("LIBRETA_MATHJAX_RECORD")?.let { systemProperty("libreta.mathjax.record", it) }
    inputs.dir(rootProject.projectDir.resolve("../shared/mathjax")).withPathSensitivity(PathSensitivity.RELATIVE)
        .withPropertyName("mathjax")
    // Swift CLI used by the cross-check tests (built by `make conformance`); skipped when absent.
    System.getenv("LIBRETA_CLI")?.takeIf { it.isNotEmpty() && file(it).isFile }?.let {
        systemProperty("libreta.cli", it)
        inputs.file(it).withPropertyName("libretaCli")
    }
    // Nothing may fall back to a real library: LIBRETA_HOME points at a throwaway directory.
    environment("LIBRETA_HOME", temporaryDir.resolve("home").path)
    maxHeapSize = "2g"
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
