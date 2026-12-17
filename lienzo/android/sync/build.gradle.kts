// :sync — Lienzo sync adapter (twin of the Swift LienzoSync target): board documents with logical IDs, export, apply
// and trash over dev.mochila:sync-core. Pure JVM: no sockets (the transport lives in dev.mochila:sync-net).
plugins {
    alias(libs.plugins.kotlin.jvm)
}

group = "dev.lienzo"

base {
    archivesName.set("sync")
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    api(project(":core"))
    api("dev.mochila:sync-core")
    testImplementation(libs.junit)
    // SyncInteropTest: TLS sessions with the Swift CLI (JSSE transport); the adapter itself never links it.
    testImplementation("dev.mochila:sync-net")
}

tasks.test {
    val conformanceDir = rootProject.projectDir.resolve("../conformance").canonicalFile
    systemProperty("lienzo.conformance.dir", conformanceDir.path)
    inputs.dir(conformanceDir).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("conformance")
    // Swift CLI for the Swift <-> Kotlin cross-checks (make conformance / sync-interop builds it); skipped when absent.
    System.getenv("LIENZO_CLI")?.takeIf { file(it).isFile }?.let {
        systemProperty("lienzo.cli", it)
        inputs.file(it).withPropertyName("lienzoCli")
    }
    // make sync-interop: a missing CLI fails the cross-checks instead of skipping them.
    if (System.getenv("LIENZO_SYNC_REQUIRE_CLI") == "1") systemProperty("lienzo.sync.requireCli", "1")
    environment("LIENZO_HOME", temporaryDir.resolve("home").path)
    environment("LIENZO_NO_NETWORK", "1")
    environment("LIENZO_NO_OPEN", "1")
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
