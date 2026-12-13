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

rootProject.name = "lecturas"

// LibretaCore's Kotlin port (dev.libreta.core) by path, never copied (docs/SPEC.md «Architecture»): Libreta's Gradle
// build is included as a composite build and its :core project stands in for the module dev.libreta:core.
includeBuild("../../libreta/android") {
    dependencySubstitution {
        substitute(module("dev.libreta:core")).using(project(":core"))
    }
}

// :core — Kotlin/JVM port of LecturasCore (docs/CORE_API.md, docs/ANDROID_NOTES.md).
include(":core")
// :app — Compose UI (included once its module exists).
if (file("app/build.gradle.kts").isFile) include(":app")
