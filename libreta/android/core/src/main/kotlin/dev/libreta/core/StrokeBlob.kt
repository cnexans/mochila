package dev.libreta.core

/** One input sample of a stroke, in page coordinates (LibretaCore `StrokePoint`). */
data class StrokePoint(
    val x: Double,
    val y: Double,
    /** 0…1; null for mouse/finger. */
    val pressure: Double? = null,
    /** Degrees 0…90 from perpendicular. */
    val tilt: Double = 0.0,
    /** Degrees 0…360 (0 = +x, clockwise). Highlighters store the barrel roll here. */
    val azimuth: Double = 0.0,
    /** Milliseconds since the first sample. */
    val time: Double = 0.0,
) {
    val point: Point get() = Point(x, y)

    override fun equals(other: Any?): Boolean = other is StrokePoint && other.x == x && other.y == y &&
        (other.pressure == null && pressure == null || other.pressure != null && pressure != null && other.pressure == pressure) &&
        other.tilt == tilt && other.azimuth == azimuth && other.time == time

    override fun hashCode(): Int = listOf(x, y, pressure ?: -1.0, tilt, azimuth, time).fold(0) { a, v -> a * 31 + h(v) }
}

/** The `LBS1` stroke point blob (LibretaCore `StrokeBlob`; layout in docs/CORE_API.md). Identical bytes in both cores. */
object StrokeBlob {
    private val MAGIC = byteArrayOf('L'.code.toByte(), 'B'.code.toByte(), 'S'.code.toByte(), '1'.code.toByte())
    const val UNITS_PER_POINT = 20.0
    const val MAX_POINTS = 100_000
    const val MAX_COORDINATE = 1_000_000.0
    const val FLAG_PRESSURE_ABSENT = 1

    data class Decoded(val points: List<StrokePoint>, val pressureAbsent: Boolean)

    /** Rounds half away from zero. */
    fun roundHalfAway(v: Double): Long {
        val m = Math.floor(Math.abs(v) + 0.5)
        val r = m.toLong()
        return if (v < 0) -r else r
    }

    fun encode(points: List<StrokePoint>): ByteArray {
        if (points.size > MAX_POINTS) invalid("El trazo tiene demasiados puntos (${points.size}, máximo $MAX_POINTS)")
        val pressureAbsent = points.isNotEmpty() && points.all { it.pressure == null }
        val out = java.io.ByteArrayOutputStream(9 + points.size * 8)
        out.write(MAGIC)
        val n = points.size
        out.write(n and 0xFF); out.write((n shr 8) and 0xFF); out.write((n shr 16) and 0xFF); out.write((n ushr 24) and 0xFF)
        out.write(if (pressureAbsent) FLAG_PRESSURE_ABSENT else 0)
        var px = 0L
        var py = 0L
        var pt = 0L
        for (p in points) {
            if (!p.x.isFinite() || !p.y.isFinite() || Math.abs(p.x) > MAX_COORDINATE || Math.abs(p.y) > MAX_COORDINATE) {
                invalid("Coordenada de trazo fuera de rango")
            }
            val qx = roundHalfAway(p.x * UNITS_PER_POINT)
            val qy = roundHalfAway(p.y * UNITS_PER_POINT)
            writeVarint(zigzag(qx - px), out)
            writeVarint(zigzag(qy - py), out)
            px = qx; py = qy
            out.write(pressureByte(p.pressure))
            out.write(tiltByte(p.tilt))
            out.write(azimuthByte(p.azimuth))
            val t = if (p.time.isFinite()) roundHalfAway(swiftMax(p.time, 0.0)) else 0L
            val qt = Math.max(t, pt)
            writeVarint(qt - pt, out)
            pt = qt
        }
        return out.toByteArray()
    }

    fun decode(data: ByteArray): Decoded {
        fun bad(why: String) = LibretaException.invalid("Trazo dañado: $why")
        val bytes = data
        if (bytes.size < 9 || !(bytes[0] == MAGIC[0] && bytes[1] == MAGIC[1] && bytes[2] == MAGIC[2] && bytes[3] == MAGIC[3])) {
            throw bad("cabecera LBS1 ausente")
        }
        fun u(i: Int) = bytes[i].toInt() and 0xFF
        val count = u(4).toLong() or (u(5).toLong() shl 8) or (u(6).toLong() shl 16) or (u(7).toLong() shl 24)
        if (count > MAX_POINTS) throw bad("demasiados puntos ($count)")
        val flags = u(8)
        if (flags and FLAG_PRESSURE_ABSENT.inv() != 0) throw bad("indicadores desconocidos")
        val pressureAbsent = flags and FLAG_PRESSURE_ABSENT != 0
        if (count * 6 > bytes.size - 9) throw bad("datos truncados")
        val pos = intArrayOf(9)
        val points = ArrayList<StrokePoint>(count.toInt())
        var qx = 0L
        var qy = 0L
        var qt = 0L
        repeat(count.toInt()) {
            val dx = readVarint(bytes, pos) ?: throw bad("datos truncados")
            val dy = readVarint(bytes, pos) ?: throw bad("datos truncados")
            val nx = addExact(qx, unzigzag(dx)) ?: throw bad("coordenada fuera de rango")
            val ny = addExact(qy, unzigzag(dy)) ?: throw bad("coordenada fuera de rango")
            qx = nx; qy = ny
            if (pos[0] + 3 > bytes.size) throw bad("datos truncados")
            val pb = u(pos[0])
            val tb = u(pos[0] + 1)
            val ab = u(pos[0] + 2)
            pos[0] += 3
            val dt = readVarint(bytes, pos) ?: throw bad("datos truncados")
            // Unsigned dt must be ≤ Int64.max / 2.
            if (dt < 0 || dt > Long.MAX_VALUE / 2) throw bad("tiempo fuera de rango")
            qt = addExact(qt, dt) ?: throw bad("tiempo fuera de rango")
            val x = qx.toDouble() / UNITS_PER_POINT
            val y = qy.toDouble() / UNITS_PER_POINT
            if (Math.abs(x) > MAX_COORDINATE || Math.abs(y) > MAX_COORDINATE) throw bad("coordenada fuera de rango")
            points.add(
                StrokePoint(
                    x, y, if (pressureAbsent) null else pb.toDouble() / 255, tb.toDouble() / 255 * 90,
                    ab.toDouble() / 256 * 360, qt.toDouble(),
                ),
            )
        }
        if (pos[0] != bytes.size) throw bad("bytes sobrantes")
        return Decoded(points, pressureAbsent)
    }

    /** The points exactly as they read back after storage. */
    fun quantized(points: List<StrokePoint>): List<StrokePoint> = decode(encode(points)).points

    private fun addExact(a: Long, b: Long): Long? = try {
        Math.addExact(a, b)
    } catch (e: ArithmeticException) {
        null
    }

    fun pressureByte(p: Double?): Int {
        if (p == null || !p.isFinite()) return 128
        return roundHalfAway(swiftMin(swiftMax(p, 0.0), 1.0) * 255).toInt()
    }

    fun tiltByte(t: Double): Int {
        if (!t.isFinite()) return 0
        return roundHalfAway(swiftMin(swiftMax(t, 0.0), 90.0) / 90 * 255).toInt()
    }

    fun azimuthByte(a: Double): Int {
        if (!a.isFinite()) return 0
        var n = a % 360.0
        if (n < 0) n += 360
        return (roundHalfAway(n / 360 * 256) % 256).toInt()
    }

    private fun zigzag(n: Long): Long = (n shl 1) xor (n shr 63)
    private fun unzigzag(u: Long): Long = (u ushr 1) xor -(u and 1)

    private fun writeVarint(value: Long, out: java.io.ByteArrayOutputStream) {
        var v = value
        while (java.lang.Long.compareUnsigned(v, 0x80) >= 0) {
            out.write(((v and 0x7F) or 0x80).toInt())
            v = v ushr 7
        }
        out.write(v.toInt())
    }

    /** LEB128 (≤ 10 bytes, no overflow): an unsigned 64-bit value in a Long; null when truncated or malformed. */
    private fun readVarint(bytes: ByteArray, pos: IntArray): Long? {
        var result = 0L
        var shift = 0
        for (i in 0 until 10) {
            if (pos[0] >= bytes.size) return null
            val b = bytes[pos[0]].toInt() and 0xFF
            pos[0]++
            if (i == 9 && b > 1) return null
            result = result or ((b and 0x7F).toLong() shl shift)
            if (b and 0x80 == 0) return result
            shift += 7
        }
        return null
    }
}
