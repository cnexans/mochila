// MochilaSync for the JVM and Android, consumed by the Libreta and Lienzo Android builds through includeBuild.
// Modules: :core (pure Kotlin/JVM twin of MochilaSyncCore), :net (JSSE TLS, DER, pairing), :peer (interop peer).
// :android is added by track T4 (sync/CONTRACTS.md).
plugins {
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.android.library) apply false
    alias(libs.plugins.kotlin.android) apply false
}

allprojects {
    group = "dev.mochila"
}
