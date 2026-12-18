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

rootProject.name = "lienzo"
include(":core", ":app")
// :sync — Lienzo sync adapter (dev.lienzo:sync): board documents over the shared engine dev.mochila:sync-core.
include(":sync")

// MochilaSync (sync/android, sync/CONTRACTS.md) by path, like Lecturas consumes Libreta: the included build stands in
// for the dev.mochila:sync-* modules. Only :app and the :sync adapter use it; :core never does.
includeBuild("../../sync/android") {
    // Named: its directory is «android» like this build's. Keep a single block.
    name = "mochila-sync"
    dependencySubstitution {
        substitute(module("dev.mochila:sync-core")).using(project(":core"))
        substitute(module("dev.mochila:sync-net")).using(project(":net"))
        substitute(module("dev.mochila:sync-android")).using(project(":android"))
    }
}
