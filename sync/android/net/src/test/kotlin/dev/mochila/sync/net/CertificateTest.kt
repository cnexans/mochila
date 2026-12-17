package dev.mochila.sync.net

import java.io.ByteArrayInputStream
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.interfaces.ECPublicKey
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class CertificateTest {
    @Test
    fun vectorsRebuildByteForByte() {
        val vectors = Corpus.json("certs/vectors.json")["vectors"]!!.items
        assertTrue(vectors.isNotEmpty())
        for (v in vectors) {
            val material = hexBytes(v["privateKey"]!!.str) + hexBytes(v["publicKey"]!!.str)
            val pair = SyncCertificate.keyPair(material)
            val publicKey = pair.public as ECPublicKey
            assertEquals(v["publicKey"]!!.str, hexString(SyncCertificate.x963(publicKey)))
            assertEquals(v["spki"]!!.str, hexString(SyncCertificate.spki(publicKey)))
            assertArrayEquals("JCA's own SPKI agrees", publicKey.encoded, SyncCertificate.spki(publicKey))
            assertEquals(v["pin"]!!.str, SyncCertificate.pin(publicKey).value)
            assertEquals(v["serial"]!!.str, hexString(SyncCertificate.serial(SyncCertificate.spki(publicKey))))
            val tbs = SyncCertificate.tbs(publicKey)
            assertEquals(v["tbs"]!!.str, hexString(tbs))
            val signature = hexBytes(v["signature"]!!.str)
            assertTrue(Signature.getInstance("SHA256withECDSA").run { initVerify(publicKey); update(tbs); verify(signature) })
            assertEquals(v["certificate"]!!.str, hexString(SyncCertificate.assemble(tbs, signature)))
            assertArrayEquals(material, SyncCertificate.material(pair))

            val identity = SyncCertificate.selfSigned(pair)
            assertEquals(v["pin"]!!.str, identity.pin.value)
            val parsed = CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(identity.certificateDer))
            parsed.verify(publicKey)
            assertEquals(v["pin"]!!.str, SyncCertificate.pin(parsed)!!.value)
        }
    }

    @Test
    fun keyStorageRoundTripsAndFileIsPrivate() {
        val dir = Files.createTempDirectory("mochila-keys").toFile()
        try {
            for (storage in listOf(SyncMemoryKeyStorage(), SyncFileKeyStorage(dir))) {
                val provider = SyncKeyStorageIdentityProvider(storage)
                val first = provider.loadOrCreate("libreta")
                assertEquals(first.pin, provider.loadOrCreate("libreta").pin)
                assertNotEquals("keys are per app", first.pin, provider.loadOrCreate("lienzo").pin)
                provider.reset("libreta")
                assertNotEquals(first.pin, provider.loadOrCreate("libreta").pin)
            }
            assertEquals("rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(dir.resolve("libreta.p256").toPath())))
            dir.resolve("bad.p256").writeText("zz\n")
            assertThrows(SyncKeyStorageException::class.java) { SyncKeyStorageIdentityProvider(SyncFileKeyStorage(dir)).loadOrCreate("bad") }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun keyMaterialMustMatchItsPublicPoint() {
        val a = SyncCertificate.material(SyncCertificate.generate())
        val b = SyncCertificate.material(SyncCertificate.generate())
        assertThrows(SyncKeyStorageException::class.java) { SyncCertificate.keyPair(a.copyOfRange(0, 32) + b.copyOfRange(32, 97)) }
        SyncCertificate.keyPair(a)
    }
}
