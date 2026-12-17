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
// MochilaSync (dev.mochila:sync-core) by path for the sync adapter (docs/2026/12-15-sincronizacion-local); Lecturas
// reaches it only transitively and never depends on :sync.
includeBuild("../../sync/android") {
    // Both checkouts are named `android`; a distinct build name keeps the build paths apart when Lecturas includes
    // this build (Gradle refuses two included builds with the same path).
    name = "mochila-sync"
    dependencySubstitution {
        substitute(module("dev.mochila:sync-core")).using(project(":core"))
    }
}
// :sync — the Libreta sync adapter (dev.libreta:sync): LibretaCore + MochilaSync core, no network code.
include(":sync")
