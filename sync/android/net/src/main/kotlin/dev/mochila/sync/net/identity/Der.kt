package dev.mochila.sync.net

import java.io.ByteArrayOutputStream

/** The DER encodings a self-signed P-256 certificate needs (X.690). Must produce the same bytes as DER.swift. */
internal object Der {
    fun tlv(tag: Int, content: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(tag)
        val n = content.size
        if (n < 0x80) {
            out.write(n)
        } else {
            val lengthBytes = ArrayList<Int>()
            var rest = n
            while (rest > 0) {
                lengthBytes.add(0, rest and 0xFF)
                rest = rest ushr 8
            }
            out.write(0x80 or lengthBytes.size)
            lengthBytes.forEach { out.write(it) }
        }
        out.write(content)
        return out.toByteArray()
    }

    private fun concat(items: List<ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        items.forEach { out.write(it) }
        return out.toByteArray()
    }

    fun sequence(vararg items: ByteArray) = tlv(0x30, concat(items.toList()))
    fun set(vararg items: ByteArray) = tlv(0x31, concat(items.toList()))
    fun explicit(number: Int, content: ByteArray) = tlv(0xA0 or number, content)

    /** A nonnegative INTEGER from big-endian magnitude bytes, minimally encoded. */
    fun unsignedInteger(magnitude: ByteArray): ByteArray {
        var bytes = magnitude.dropWhile { it.toInt() == 0 }.toByteArray()
        if (bytes.isEmpty()) bytes = byteArrayOf(0)
        if (bytes[0].toInt() and 0x80 != 0) bytes = byteArrayOf(0) + bytes
        return tlv(0x02, bytes)
    }

    fun oid(vararg arcs: Long): ByteArray {
        val body = ByteArrayOutputStream()
        body.write((arcs[0] * 40 + arcs[1]).toInt())
        for (arc in arcs.drop(2)) {
            val chunk = ArrayList<Int>()
            chunk.add((arc and 0x7F).toInt())
            var rest = arc ushr 7
            while (rest > 0) {
                chunk.add(0, (0x80L or (rest and 0x7F)).toInt())
                rest = rest ushr 7
            }
            chunk.forEach { body.write(it) }
        }
        return tlv(0x06, body.toByteArray())
    }

    fun bitString(bytes: ByteArray) = tlv(0x03, byteArrayOf(0) + bytes)
    fun utf8String(s: String) = tlv(0x0C, s.toByteArray(Charsets.UTF_8))
    fun utcTime(s: String) = tlv(0x17, s.toByteArray(Charsets.US_ASCII))
    fun generalizedTime(s: String) = tlv(0x18, s.toByteArray(Charsets.US_ASCII))

    val EC_PUBLIC_KEY = oid(1, 2, 840, 10045, 2, 1)
    val PRIME256V1 = oid(1, 2, 840, 10045, 3, 1, 7)
    val ECDSA_WITH_SHA256 = oid(1, 2, 840, 10045, 4, 3, 2)
    val COMMON_NAME = oid(2, 5, 4, 3)
}
