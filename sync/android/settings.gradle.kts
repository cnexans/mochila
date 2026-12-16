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
