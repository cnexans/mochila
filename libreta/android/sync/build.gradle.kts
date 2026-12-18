// :sync — the Libreta personal-device sync adapter (dev.libreta:sync; Swift twin: the LibretaSync target). Pure
// Kotlin/JVM over :core and MochilaSync's :core (dev.mochila:sync-core, included from ../../sync/android). No network
// code: transport and discovery live in the app.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

group = "dev.libreta"

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        optIn.add("dev.libreta.core.LibretaSyncApi")
        optIn.add("dev.libreta.core.LibretaInternalApi")
    }
}

dependencies {
    api(project(":core"))
    api("dev.mochila:sync-core")
    testImplementation(libs.junit)
    // SyncInteropTest only: TLS 1.3 transport and pairing to talk to the Swift CLI. The adapter itself has no network code.
    testImplementation("dev.mochila:sync-net")
    testImplementation(testFixtures(project(":core")))
}

tasks.test {
    val conformanceDir = rootProject.projectDir.resolve("../conformance").canonicalFile
    systemProperty("libreta.conformance.dir", conformanceDir.path)
    inputs.dir(conformanceDir).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("conformance")
    val cli = System.getenv("LIBRETA_CLI")?.takeIf { it.isNotEmpty() && file(it).isFile }
    if (cli != null) {
        systemProperty("libreta.cli", cli)
        inputs.file(cli).withPropertyName("libretaCli")
    } else {
        // Without the Swift CLI every SyncInteropTest case only skips. Leaving the class out keeps a CLI-less run
        // (sync-conformance, sync-test) from replacing the report `make sync-interop` checked with 7 skips.
        filter.excludeTestsMatching("dev.libreta.sync.SyncInteropTest")
    }
    environment("LIBRETA_HOME", temporaryDir.resolve("home").path)
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
