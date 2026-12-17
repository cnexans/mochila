package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncIdentityProvider
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.digest
import java.io.File
import java.math.BigInteger
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.PublicKey
import java.security.Signature
import java.security.cert.Certificate
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec

/**
 * Self-signed X.509 v3 for a P-256 key, written by hand in DER (WIRE.md «Identity and TLS»). Peers trust only the SPKI
 * pin; the TBS depends on the public key alone (conformance/certs). Twin of SyncCertificate.swift.
 */
object SyncCertificate {
    const val COMMON_NAME = "mochila-sync"
    const val NOT_BEFORE = "260101000000Z"
    const val NOT_AFTER = "99991231235959Z"

    /** Uncompressed point 0x04 ‖ X ‖ Y. */
    fun x963(publicKey: ECPublicKey): ByteArray =
        byteArrayOf(4) + fixed32(publicKey.w.affineX) + fixed32(publicKey.w.affineY)

    fun spki(x963: ByteArray): ByteArray =
        Der.sequence(Der.sequence(Der.EC_PUBLIC_KEY, Der.PRIME256V1), Der.bitString(x963))

    fun spki(publicKey: ECPublicKey) = spki(x963(publicKey))

    fun pin(publicKey: ECPublicKey): Sha256Hex = Sha256Hex.digest(spki(publicKey))

    /** The pin of a certificate presented in TLS (its key only). Null for anything but a P-256 key. */
    fun pin(certificate: Certificate): Sha256Hex? {
        val key = certificate.publicKey as? ECPublicKey ?: return null
        if (key.params.curve.field.fieldSize != 256 || key.params.order != p256().order) return null
        return pin(key)
    }

    internal fun serial(spki: ByteArray): ByteArray {
        val bytes = MessageDigest.getInstance("SHA-256").digest(spki).copyOf(16)
        bytes[0] = ((bytes[0].toInt() and 0x3F) or 0x40).toByte()
        return bytes
    }

    fun tbs(publicKey: ECPublicKey): ByteArray {
        val spkiBytes = spki(publicKey)
        val name = Der.sequence(Der.set(Der.sequence(Der.COMMON_NAME, Der.utf8String(COMMON_NAME))))
        return Der.sequence(
            Der.explicit(0, Der.unsignedInteger(byteArrayOf(2))),
            Der.unsignedInteger(serial(spkiBytes)),
            Der.sequence(Der.ECDSA_WITH_SHA256),
            name,
            Der.sequence(Der.utcTime(NOT_BEFORE), Der.generalizedTime(NOT_AFTER)),
            name,
            spkiBytes,
        )
    }

    fun assemble(tbs: ByteArray, signatureDer: ByteArray): ByteArray =
        Der.sequence(tbs, Der.sequence(Der.ECDSA_WITH_SHA256), Der.bitString(signatureDer))

    fun selfSigned(keyPair: KeyPair): SyncLocalIdentity {
        val publicKey = keyPair.public as ECPublicKey
        val tbs = tbs(publicKey)
        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(keyPair.private)
        signer.update(tbs)
        return SyncLocalIdentity(keyPair.private, assemble(tbs, signer.sign()), pin(publicKey))
    }

    fun p256(): ECParameterSpec {
        val parameters = AlgorithmParameters.getInstance("EC")
        parameters.init(ECGenParameterSpec("secp256r1"))
        return parameters.getParameterSpec(ECParameterSpec::class.java)
    }

    fun generate(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()

    /** Key material: 32-byte scalar ‖ 65-byte uncompressed public point (the Swift layout). */
    fun material(keyPair: KeyPair): ByteArray =
        fixed32((keyPair.private as ECPrivateKey).s) + x963(keyPair.public as ECPublicKey)

    fun keyPair(material: ByteArray): KeyPair {
        if (material.size != 97 || material[32].toInt() != 4) throw SyncKeyStorageException()
        val spec = p256()
        val factory = KeyFactory.getInstance("EC")
        val d = BigInteger(1, material.copyOfRange(0, 32))
        val x = BigInteger(1, material.copyOfRange(33, 65))
        val y = BigInteger(1, material.copyOfRange(65, 97))
        val pair = try {
            KeyPair(
                factory.generatePublic(ECPublicKeySpec(ECPoint(x, y), spec)),
                factory.generatePrivate(ECPrivateKeySpec(d, spec)),
            )
        } catch (e: Exception) {
            throw SyncKeyStorageException()
        }
        if (!matches(pair.private, pair.public)) throw SyncKeyStorageException()
        return pair
    }

    private fun matches(privateKey: PrivateKey, publicKey: PublicKey): Boolean {
        val probe = "mochila-sync key check".toByteArray()
        val signature = Signature.getInstance("SHA256withECDSA").run { initSign(privateKey); update(probe); sign() }
        return Signature.getInstance("SHA256withECDSA").run { initVerify(publicKey); update(probe); verify(signature) }
    }

    private fun fixed32(n: BigInteger): ByteArray {
        val raw = n.toByteArray().dropWhile { it.toInt() == 0 }.toByteArray()
        require(raw.size <= 32)
        return ByteArray(32 - raw.size) + raw
    }
}

class SyncKeyStorageException : Exception("corrupt key material")

/** Storage for the per-app key material. The apps use AndroidKeyStore; the CLI, :peer and tests use these. */
interface SyncKeyStorage {
    fun load(app: String): ByteArray?
    fun store(material: ByteArray, app: String)
    fun delete(app: String)
}

class SyncMemoryKeyStorage : SyncKeyStorage {
    private val items = HashMap<String, ByteArray>()
    @Synchronized override fun load(app: String) = items[app]?.copyOf()
    @Synchronized override fun store(material: ByteArray, app: String) { items[app] = material.copyOf() }
    @Synchronized override fun delete(app: String) { items.remove(app) }
}

/** `<directory>/<app>.p256` as lowercase hex, mode 0600. Test and CLI only. */
class SyncFileKeyStorage(val directory: File) : SyncKeyStorage {
    private fun file(app: String) = directory.resolve("$app.p256")

    override fun load(app: String): ByteArray? {
        val f = file(app)
        if (!f.exists()) return null
        val text = f.readText().trim()
        if (text.length % 2 != 0 || !text.all { it in '0'..'9' || it in 'a'..'f' }) throw SyncKeyStorageException()
        return ByteArray(text.length / 2) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    }

    override fun store(material: ByteArray, app: String) {
        directory.mkdirs()
        val path = file(app).toPath()
        if (!Files.exists(path)) Files.createFile(path, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        Files.setPosixFilePermissions(path, PosixFilePermissions.fromString("rw-------"))
        Files.writeString(path, material.joinToString("") { "%02x".format(it.toInt() and 0xFF) } + "\n")
    }

    override fun delete(app: String) {
        file(app).delete()
    }
}

class SyncKeyStorageIdentityProvider(val storage: SyncKeyStorage) : SyncIdentityProvider {
    override fun loadOrCreate(app: String): SyncLocalIdentity {
        storage.load(app)?.let { return SyncCertificate.selfSigned(SyncCertificate.keyPair(it)) }
        val pair = SyncCertificate.generate()
        storage.store(SyncCertificate.material(pair), app)
        return SyncCertificate.selfSigned(pair)
    }

    override fun reset(app: String) = storage.delete(app)
}
