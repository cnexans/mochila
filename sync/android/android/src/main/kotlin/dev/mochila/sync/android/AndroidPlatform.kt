package dev.mochila.sync.android

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.StatFs
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import dev.mochila.sync.net.SyncCertificate
import dev.mochila.sync.digest
import dev.mochila.sync.SyncFreeSpaceProvider
import dev.mochila.sync.SyncIdentityProvider
import dev.mochila.sync.SyncLifecycleController
import dev.mochila.sync.SyncLifecycleEvent
import dev.mochila.sync.SyncLocalIdentity
import java.io.File
import java.math.BigInteger
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.spec.ECGenParameterSpec
import java.util.Date
import javax.security.auth.x500.X500Principal

/** Free bytes on the volume holding [path] (the library database) via StatFs. */
class StatFsFreeSpaceProvider(private val path: File) : SyncFreeSpaceProvider {
    override fun freeBytes(): Long {
        var probe: File? = path
        while (probe != null && !probe.exists()) probe = probe.parentFile
        return probe?.let { StatFs(it.path).availableBytes } ?: 0
    }
}

/**
 * The per-app P-256 identity in AndroidKeyStore (non-extractable). The TLS certificate is the WIRE encoder's, signed
 * by the KeyStore key; peers trust only the SPKI pin, never the certificate fields, so it carries no device data.
 */
class AndroidKeyStoreIdentityProvider : SyncIdentityProvider {
    private fun keyStore() = KeyStore.getInstance(KEYSTORE).apply { load(null) }

    override fun loadOrCreate(app: String): SyncLocalIdentity {
        val ks = keyStore()
        val alias = alias(app)
        if (!ks.containsAlias(alias)) {
            val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE)
            generator.initialize(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_NONE, KeyProperties.DIGEST_SHA256)
                    .setCertificateSubject(X500Principal("CN=mochila"))
                    .setCertificateSerialNumber(BigInteger.ONE)
                    .setCertificateNotBefore(Date(0))
                    .setCertificateNotAfter(Date(4_102_444_800_000)) // 2100-01-01
                    .build(),
            )
            generator.generateKeyPair()
        }
        val entry = ks.getEntry(alias, null) as KeyStore.PrivateKeyEntry
        // Present the WIRE «Identity and TLS» certificate (the shared DER encoder: CN=mochila-sync, serial from the
        // SPKI, fixed validity) signed inside AndroidKeyStore, so every platform emits the same certificate shape
        // and the certificate vectors cover production Android. The KeyStore's own placeholder certificate is
        // only the container's.
        return SyncCertificate.selfSigned(KeyPair(entry.certificate.publicKey, entry.privateKey))
    }

    override fun reset(app: String) {
        val ks = keyStore()
        if (ks.containsAlias(alias(app))) ks.deleteEntry(alias(app))
    }

    companion object {
        private const val KEYSTORE = "AndroidKeyStore"
        fun alias(app: String) = "dev.mochila.sync.$app"
    }
}

/**
 * Feeds process foreground/background (ProcessLifecycleOwner) and default-network changes (ConnectivityManager) to the
 * lifecycle engine. Call [attach] and [detach] on the main thread. The app must hold ACCESS_NETWORK_STATE.
 */
class SyncAndroidLifecycle(context: Context, private val controller: SyncLifecycleController) : DefaultLifecycleObserver {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private var attached = false

    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = controller.handle(SyncLifecycleEvent.NetworkChanged(available = true))
        override fun onLost(network: Network) = controller.handle(SyncLifecycleEvent.NetworkChanged(available = false))
    }

    fun attach() {
        if (attached) return
        attached = true
        ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        runCatching { connectivity.registerDefaultNetworkCallback(network) }
    }

    fun detach() {
        if (!attached) return
        attached = false
        ProcessLifecycleOwner.get().lifecycle.removeObserver(this)
        runCatching { connectivity.unregisterNetworkCallback(network) }
    }

    override fun onStart(owner: LifecycleOwner) = controller.handle(SyncLifecycleEvent.Foreground)
    override fun onStop(owner: LifecycleOwner) = controller.handle(SyncLifecycleEvent.Background)
}
