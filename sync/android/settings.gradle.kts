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
// :android — NsdManager discovery, AndroidKeyStore identity, StatFs free space and process lifecycle hooks
// (dev.mochila:sync-android). Needs an Android SDK; a JVM-only checkout (no ANDROID_HOME, ANDROID_SDK_ROOT,
// local.properties sdk.dir or ~/Library/Android/sdk) still builds and tests :core, :net and :peer.
val androidSdk = listOfNotNull(System.getenv("ANDROID_HOME"), System.getenv("ANDROID_SDK_ROOT"))
    .plus(file("local.properties").takeIf { it.isFile }?.readLines()?.firstOrNull { it.startsWith("sdk.dir=") }?.substringAfter("="))
    .plus(System.getProperty("user.home") + "/Library/Android/sdk")
    .filterNotNull()
    .any { file(it).isDirectory }
if (androidSdk) include(":android")
