import java.util.Properties

// :core — Kotlin/JVM port of LienzoCore (storage + behavior). No Android dependencies: it runs in JVM
// unit tests and inside the app. SQLite comes from androidx.sqlite's bundled driver (same engine on the
// JVM and on Android, with FTS5 and JSON1).
plugins {
    alias(libs.plugins.kotlin.jvm)
    // The conformance runner (src/testFixtures) is shared by the JVM tests and :app's instrumented tests.
    `java-test-fixtures`
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

// Link-preview pixels on Android (BitmapFactory, PdfRenderer: src/android) are compiled against android.jar but
// never linked on the JVM: PreviewImaging loads AndroidPreviewImaging by name only when android.* exists.
val androidJar: File? = run {
    val props = rootProject.file("local.properties").takeIf { it.isFile }?.let { f ->
        Properties().apply { f.inputStream().use { load(it) } }
    }
    val sdk = props?.getProperty("sdk.dir") ?: System.getenv("ANDROID_HOME") ?: System.getenv("ANDROID_SDK_ROOT")
        ?: "${System.getProperty("user.home")}/Library/Android/sdk"
    file(sdk).resolve("platforms").listFiles()?.filter { it.resolve("android.jar").isFile }
        ?.maxByOrNull { it.name.removePrefix("android-").toIntOrNull() ?: 0 }?.resolve("android.jar")
}
// Only the android.* classes: the jar's own java.* stubs (with Android nullability annotations) must not shadow the
// JDK while compiling :core.
val androidStubs by tasks.registering(Jar::class) {
    description = "android.* classes of the SDK's android.jar, to compile src/android against."
    archiveFileName.set("android-stubs.jar")
    destinationDirectory.set(layout.buildDirectory.dir("android-stubs"))
    from(zipTree(androidJar ?: error("Android SDK platform (android.jar) not found: set sdk.dir in local.properties"))) {
        include("android/**")
    }
}
sourceSets.main {
    kotlin.srcDir("src/android/kotlin")
}

dependencies {
    api(libs.androidx.sqlite)
    implementation(libs.androidx.sqlite.bundled)
    api(libs.kotlinx.coroutines.core)
    // Link-preview network transport (OkHttpTransport): its Dns hook pins each connection to the addresses that were
    // checked. Same version Coil 2.7 already brings into the app, so the APK gains nothing.
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    compileOnly(files(androidStubs))

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    // JVM tests render PDF pages with PDFBox (JvmPreviewImaging); the app uses PdfRenderer.
    testImplementation("org.apache.pdfbox:pdfbox:3.0.3")
}

// A `.lienzo` larger than the heap must stream through import and export, as on a phone (app heap ~192 MB):
// ArchiveMemoryTest runs in its own JVM with a small heap, and only there.
val boundedHeapTest by tasks.registering(Test::class) {
    description = "Streams a .lienzo archive larger than the test JVM's heap."
    group = "verification"
    testClassesDirs = sourceSets.test.get().output.classesDirs
    classpath = sourceSets.test.get().runtimeClasspath
    filter { includeTestsMatching("dev.lienzo.core.ArchiveMemoryTest") }
    maxHeapSize = "96m"
    environment("LIENZO_HOME", temporaryDir.resolve("home").path)
    environment("LIENZO_NO_NETWORK", "1")
    environment("LIENZO_NO_OPEN", "1")
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}

tasks.test {
    dependsOn(boundedHeapTest)
    filter { excludeTestsMatching("dev.lienzo.core.ArchiveMemoryTest") }
    // The conformance corpus lives at the repository root (../conformance), shared with the Swift tests.
    val conformanceDir = rootProject.projectDir.resolve("../conformance").canonicalFile
    systemProperty("lienzo.conformance.dir", conformanceDir.path)
    // The corpus is a test input: editing a fixture or a golden re-runs the tests.
    inputs.dir(conformanceDir).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("conformance")
    // Swift CLI used by the cross-check tests (built by `make conformance`); skipped when absent.
    System.getenv("LIENZO_CLI")?.takeIf { file(it).isFile }?.let {
        systemProperty("lienzo.cli", it)
        inputs.file(it).withPropertyName("lienzoCli")
    }
    // Re-record conformance/archives/kotlin-core.lienzo (LIENZO_CONFORMANCE_RECORD=1, as for the Swift goldens).
    if (System.getenv("LIENZO_CONFORMANCE_RECORD") == "1") {
        systemProperty("lienzo.conformance.record", "1")
        outputs.upToDateWhen { false }
    }
    // Nothing may fall back to the user's library: LIENZO_HOME points at a throwaway directory.
    environment("LIENZO_HOME", temporaryDir.resolve("home").path)
    environment("LIENZO_NO_NETWORK", "1")
    environment("LIENZO_NO_OPEN", "1")
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
