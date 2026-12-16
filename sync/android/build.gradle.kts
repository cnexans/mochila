// MochilaSync for the JVM and Android, consumed by the Libreta and Lienzo Android builds through includeBuild.
// Modules: :core (pure Kotlin/JVM twin of the Swift MochilaSyncCore).
plugins {
    alias(libs.plugins.kotlin.jvm) apply false
}

allprojects {
    group = "dev.mochila"
}
