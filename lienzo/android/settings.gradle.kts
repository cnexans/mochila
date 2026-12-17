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

// The personal-device sync engine, built from source (../../sync/android).
includeBuild("../../sync/android") {
    dependencySubstitution {
        substitute(module("dev.mochila:sync-core")).using(project(":core"))
    }
}
