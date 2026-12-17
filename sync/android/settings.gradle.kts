pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "mochila-sync"
// :core — Kotlin/JVM twin of MochilaSyncCore (dev.mochila:sync-core). Runs the shared corpus in ../conformance.
include(":core")
// :net — JSSE TLS transport, DER certificates and pairing (dev.mochila:sync-net).
include(":net")
// :peer — fake-adapter interop peer (make interop).
include(":peer")
// :android (NsdManager, AndroidKeyStore, StatFs, lifecycle) is added by track T4 with the Android Gradle plugin.
