// :net — pure-JVM TLS 1.3 transport (JSSE, pinning X509TrustManager, in-memory KeyManager), DER certificates and pairing
// (dev.mochila:sync-net). Twin of MochilaSyncNet. Owners: T3 (identity, pairing) and T4 (transport); see ../../CONTRACTS.md.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

base {
    archivesName.set("sync-net")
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
    api(project(":core"))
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
