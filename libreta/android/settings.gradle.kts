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
