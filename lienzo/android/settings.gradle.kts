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

// MochilaSync (sync/android, sync/CONTRACTS.md) by path, like Lecturas consumes Libreta: the included build stands in
// for the dev.mochila:sync-* modules. Only :app and the adapter module use it; :core never does.
includeBuild("../../sync/android") {
    dependencySubstitution {
        substitute(module("dev.mochila:sync-core")).using(project(":core"))
        substitute(module("dev.mochila:sync-net")).using(project(":net"))
    }
}
