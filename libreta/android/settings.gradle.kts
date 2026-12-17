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

rootProject.name = "libreta"
// :core — Kotlin/JVM port of LibretaCore (docs/CORE_API.md, docs/ANDROID_NOTES.md).
include(":core")
// :app — Compose UI (included once its module exists).
if (file("app/build.gradle.kts").isFile) include(":app")

// MochilaSync (sync/android, sync/CONTRACTS.md) by path, like Lecturas consumes Libreta: the included build stands in
// for the dev.mochila:sync-* modules. Only :app and the adapter module use it; :core never does.
includeBuild("../../sync/android") {
    // Named: its directory is «android» like this build's, and Lecturas includes both (nested composite).
    name = "mochila-sync"
    dependencySubstitution {
        substitute(module("dev.mochila:sync-core")).using(project(":core"))
        substitute(module("dev.mochila:sync-net")).using(project(":net"))
    }
}
