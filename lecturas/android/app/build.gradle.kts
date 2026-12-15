// :app — Lecturas for Android (Compose, Material 3). Stage 1: offline only — no INTERNET permission, no network
// library; the EPUB web view blocks every load that is not the book's own (docs/SPEC.md «EPUB», «Security»).
// The library lives in the app's private storage (filesDir/lecturas); books arrive through the system picker, «Compartir
// → Lecturas» and «Abrir con»; notes go to Libreta with an explicit intent. See docs/ANDROID_NOTES.md («App»).
import com.android.build.api.variant.AndroidComponentsExtension

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "dev.lecturas.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.lecturas.app"
        minSdk = 34
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        create("beta") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".beta"
            matchingFallbacks += "debug"
        }
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
        freeCompilerArgs += listOf("-opt-in=dev.libreta.core.LibretaInternalApi")
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // The shared conformance corpus (synthetic files, archives) ships with the instrumented tests, and the `.lecturas`
    // written by the Swift CLI for the cross-platform round trip (`make e2e-android` writes it into build/cli-fixture).
    sourceSets["androidTest"].assets.srcDir(rootProject.projectDir.resolve("../conformance"))
    sourceSets["androidTest"].assets.srcDir(layout.buildDirectory.dir("cli-fixture"))

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }

    androidResources {
        // Fonts and the paginator are read as they are (fonts are memory-mapped).
        noCompress += listOf("ttf", "js")
    }
}

// Shared files of the repository packaged as app assets: the OFL fonts (shared/fonts, Caveat from ../libreta) with
// their licenses, and the EPUB paginator (shared/epub/paginator.js, the same script Apple injects).
abstract class SharedAssetsTask : DefaultTask() {
    @get:InputDirectory
    abstract val fonts: DirectoryProperty

    @get:InputDirectory
    abstract val libretaFonts: DirectoryProperty

    @get:InputDirectory
    abstract val epub: DirectoryProperty

    /** LICENSE and THIRD_PARTY_NOTICES.md, shown by Ajustes → Acerca de → Licencias. */
    @get:InputFiles
    abstract val notices: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun copy() {
        val out = outputDir.get().asFile
        out.deleteRecursively()
        File(out, "fonts").mkdirs()
        File(out, "epub").mkdirs()
        fonts.get().asFile.listFiles { f -> f.name.endsWith(".ttf") || (f.name.startsWith("OFL-") && f.name.endsWith(".txt")) }!!
            .forEach { it.copyTo(File(out, "fonts/${it.name}")) }
        libretaFonts.get().asFile.listFiles { f -> f.name.startsWith("Caveat") || f.name == "OFL-Caveat.txt" }!!
            .forEach { it.copyTo(File(out, "fonts/${it.name}")) }
        epub.get().asFile.resolve("paginator.js").copyTo(File(out, "epub/paginator.js"))
        File(out, "about").mkdirs()
        notices.files.forEach { it.copyTo(File(out, "about/${it.name}")) }
    }
}

val sharedAssets = tasks.register<SharedAssetsTask>("lecturasSharedAssets") {
    fonts.set(rootProject.layout.projectDirectory.dir("../shared/fonts"))
    libretaFonts.set(rootProject.layout.projectDirectory.dir("../../libreta/shared/fonts"))
    epub.set(rootProject.layout.projectDirectory.dir("../shared/epub"))
    notices.from(rootProject.layout.projectDirectory.file("../LICENSE"), rootProject.layout.projectDirectory.file("../THIRD_PARTY_NOTICES.md"))
    outputDir.set(layout.buildDirectory.dir("generated/lecturas-assets"))
}

// CA1 on Android (review round 3): the synthetic corpus of `make corpus` (50 PDFs, 10 EPUBs; scripts/corpus, fixed
// seed) generated at build time into the instrumented tests' assets (`ca-corpus/pdf`, `ca-corpus/epub`). Never wst files.
private object NullOut : java.io.OutputStream() { override fun write(b: Int) {} }

abstract class CaCorpusTask : DefaultTask() {
    @get:InputFile
    abstract val script: RegularFileProperty

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @get:javax.inject.Inject
    abstract val exec: org.gradle.process.ExecOperations

    @TaskAction
    fun generate() {
        val out = outputDir.get().asFile
        out.deleteRecursively()
        val dir = File(out, "ca-corpus").apply { mkdirs() }
        exec.exec {
            commandLine("python3", "-I", script.get().asFile.absolutePath, "--out", dir.absolutePath, "--pdfs", "50", "--epubs", "10", "--seed", "1")
            standardOutput = NullOut
        }
    }
}

val caCorpus = tasks.register<CaCorpusTask>("lecturasCaCorpus") {
    script.set(rootProject.layout.projectDirectory.file("../scripts/corpus/make-corpus.py"))
    outputDir.set(layout.buildDirectory.dir("generated/ca-corpus"))
}

extensions.getByType(AndroidComponentsExtension::class.java).onVariants { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(sharedAssets, SharedAssetsTask::outputDir)
    (variant as? com.android.build.api.variant.HasAndroidTest)?.androidTest?.sources?.assets?.addGeneratedSourceDirectory(caCorpus, CaCorpusTask::outputDir)
}

dependencies {
    implementation(project(":core"))
    implementation("com.google.mlkit:text-recognition:16.0.1")
    implementation("com.google.mlkit:genai-prompt:1.0.0")
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.kotlinx.coroutines.android)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material3.adaptive)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.compose.ui.tooling.preview)
    // Low-latency ink (front-buffered rendering) and motion prediction, as Libreta (docs/ANDROID_NOTES.md «Input»).
    implementation(libs.androidx.graphics.core)
    implementation(libs.androidx.input.motionprediction)
    debugImplementation(libs.androidx.compose.ui.tooling)
    debugImplementation(libs.androidx.compose.ui.test.manifest)

    testImplementation(libs.junit)
    // JVM unit tests open real libraries: the desktop build of the bundled SQLite (its natives for the Mac).
    testImplementation("androidx.sqlite:sqlite-bundled-jvm:${libs.versions.sqlite.get()}")

    androidTestImplementation(testFixtures(project(":core")))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.core)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
}
