package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncConnector
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncNotImplemented
import dev.mochila.sync.SyncTransport
import java.security.KeyPair

/** JSSE TLSv1.3 connector with SPKI pinning (owner: T4). Compile-only stub. */
class SyncTlsConnector(val identity: SyncLocalIdentity) : SyncConnector {
    override suspend fun connect(endpoint: SyncEndpoint, pin: Sha256Hex): SyncTransport =
        throw SyncNotImplemented("SyncTlsConnector.connect (T4)")

    override suspend fun listen(port: Int, isAcceptable: (Sha256Hex) -> Boolean, accept: (SyncTransport) -> Unit): Int =
        throw SyncNotImplemented("SyncTlsConnector.listen (T4)")

    override fun stopListening() {}
}

/** Hand-written DER self-signed X.509 for a P-256 key and its SPKI pin (owner: T3). Compile-only stub. */
object SyncCertificate {
    fun selfSigned(keyPair: KeyPair): SyncLocalIdentity = throw SyncNotImplemented("SyncCertificate.selfSigned (T3)")
}
