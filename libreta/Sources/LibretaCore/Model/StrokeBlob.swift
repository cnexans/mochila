import Foundation

/// One input sample of a stroke, in page coordinates.
public struct StrokePoint: Hashable, Sendable {
    /// Page coordinates in points.
    public var x: Double
    public var y: Double
    /// Normalized force 0…1; nil when the device reports none (mouse, finger).
    public var pressure: Double?
    /// Altitude tilt away from perpendicular, degrees 0…90 (0 = pen upright).
    public var tilt: Double
    /// Azimuth, degrees 0…360 (0 = pointing to +x, clockwise since y points down).
    public var azimuth: Double
    /// Milliseconds since the first sample of the stroke.
    public var time: Double

    public init(x: Double, y: Double, pressure: Double? = nil, tilt: Double = 0, azimuth: Double = 0, time: Double = 0) {
        self.x = x; self.y = y; self.pressure = pressure; self.tilt = tilt; self.azimuth = azimuth; self.time = time
    }

    public var point: Point { Point(x, y) }
}

/// The stroke point blob, format `LBS1` (docs/SPEC.md "Stroke point encoding"; exact layout in docs/CORE_API.md and
/// pinned by `conformance/pure/stroke_blob.json`). Identical bytes in both cores.
///
/// ```
/// "LBS1"                    4 bytes ASCII
/// count                     u32 little-endian, number of points (≤ maxPoints)
/// flags                     u8: bit 0 = pressure absent for the whole stroke (every point stores 128); bits 1–7 = 0
/// per point:
///   dx, dy                  zig-zag LEB128 varint of q - previous q (previous = 0 for the first point),
///                           q = roundHalfAwayFromZero(coordinate × 20)   (1/20 pt grid)
///   pressure                u8 = roundHalfAwayFromZero(clamp(p, 0, 1) × 255), 128 when absent
///   tilt                    u8 = roundHalfAwayFromZero(clamp(tilt, 0, 90) / 90 × 255)
///   azimuth                 u8 = roundHalfAwayFromZero(a' / 360 × 256) mod 256, a' = azimuth normalized to [0, 360)
///   dt                      unsigned LEB128 varint of qt - previous qt (previous = 0),
///                           qt = max(roundHalfAwayFromZero(max(time, 0)), previous qt)   (milliseconds, non-decreasing)
/// ```
/// Decoding: x = q / 20, pressure = b / 255 (nil when the flag is set), tilt = b / 255 × 90, azimuth = b / 256 × 360,
/// time = Σ dt. Malformed blobs throw `invalid` with a Spanish message.
public enum StrokeBlob {
    public static let magic: [UInt8] = Array("LBS1".utf8)
    /// Coordinate grid: 1/20 pt.
    public static let unitsPerPoint: Double = 20
    /// Most points one stroke may have (a very long, slow stroke at 240 Hz is ~60 s).
    public static let maxPoints = 100_000
    /// Largest |coordinate| accepted (points).
    public static let maxCoordinate: Double = 1_000_000
    public static let flagPressureAbsent: UInt8 = 1

    /// Rounds half away from zero (Kotlin: `sign(v) * floor(abs(v) + 0.5)`).
    @inline(__always)
    public static func roundHalfAway(_ v: Double) -> Int64 {
        Int64((v.magnitude + 0.5).rounded(.down)) * (v < 0 ? -1 : 1)
    }

    public static func encode(_ points: [StrokePoint]) throws -> Data {
        guard points.count <= maxPoints else {
            throw LibretaError(.invalid, "El trazo tiene demasiados puntos (\(points.count), máximo \(maxPoints))")
        }
        let pressureAbsent = !points.isEmpty && points.allSatisfy { $0.pressure == nil }
        var out: [UInt8] = magic
        out.reserveCapacity(9 + points.count * 8)
        let n = UInt32(points.count)
        out.append(contentsOf: [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8(n >> 24)])
        out.append(pressureAbsent ? flagPressureAbsent : 0)
        var px: Int64 = 0, py: Int64 = 0, pt: Int64 = 0
        for p in points {
            guard p.x.isFinite, p.y.isFinite, abs(p.x) <= maxCoordinate, abs(p.y) <= maxCoordinate else {
                throw LibretaError(.invalid, "Coordenada de trazo fuera de rango")
            }
            let qx = roundHalfAway(p.x * unitsPerPoint), qy = roundHalfAway(p.y * unitsPerPoint)
            writeVarint(zigzag(qx - px), into: &out)
            writeVarint(zigzag(qy - py), into: &out)
            px = qx; py = qy
            out.append(pressureByte(p.pressure))
            out.append(tiltByte(p.tilt))
            out.append(azimuthByte(p.azimuth))
            let t = p.time.isFinite ? roundHalfAway(max(p.time, 0)) : 0
            let qt = max(t, pt)
            writeVarint(UInt64(qt - pt), into: &out)
            pt = qt
        }
        return Data(out)
    }

    public static func decode(_ data: Data) throws -> (points: [StrokePoint], pressureAbsent: Bool) {
        let bytes = [UInt8](data)
        func bad(_ why: String) -> LibretaError { LibretaError(.invalid, "Trazo dañado: \(why)") }
        guard bytes.count >= 9, Array(bytes[0..<4]) == magic else { throw bad("cabecera LBS1 ausente") }
        let count = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
        guard count <= maxPoints else { throw bad("demasiados puntos (\(count))") }
        let flags = bytes[8]
        guard flags & ~flagPressureAbsent == 0 else { throw bad("indicadores desconocidos") }
        let pressureAbsent = flags & flagPressureAbsent != 0
        // Each point takes at least 6 bytes: reject impossible counts before allocating.
        guard count * 6 <= bytes.count - 9 else { throw bad("datos truncados") }
        var pos = 9
        var points: [StrokePoint] = []
        points.reserveCapacity(count)
        var qx: Int64 = 0, qy: Int64 = 0, qt: Int64 = 0
        for _ in 0..<count {
            guard let dx = readVarint(bytes, &pos), let dy = readVarint(bytes, &pos) else { throw bad("datos truncados") }
            let (nx, o1) = qx.addingReportingOverflow(unzigzag(dx))
            let (ny, o2) = qy.addingReportingOverflow(unzigzag(dy))
            guard !o1, !o2 else { throw bad("coordenada fuera de rango") }
            qx = nx; qy = ny
            guard pos + 3 <= bytes.count else { throw bad("datos truncados") }
            let pb = bytes[pos], tb = bytes[pos + 1], ab = bytes[pos + 2]
            pos += 3
            guard let dt = readVarint(bytes, &pos) else { throw bad("datos truncados") }
            guard dt <= UInt64(Int64.max / 2) else { throw bad("tiempo fuera de rango") }
            let (nt, o3) = qt.addingReportingOverflow(Int64(dt))
            guard !o3 else { throw bad("tiempo fuera de rango") }
            qt = nt
            let x = Double(qx) / unitsPerPoint, y = Double(qy) / unitsPerPoint
            guard abs(x) <= maxCoordinate, abs(y) <= maxCoordinate else { throw bad("coordenada fuera de rango") }
            points.append(StrokePoint(x: x, y: y,
                                      pressure: pressureAbsent ? nil : Double(pb) / 255,
                                      tilt: Double(tb) / 255 * 90,
                                      azimuth: Double(ab) / 256 * 360,
                                      time: Double(qt)))
        }
        guard pos == bytes.count else { throw bad("bytes sobrantes") }
        return (points, pressureAbsent)
    }

    /// The points exactly as they will read back after storage (encode + decode). Apps render the wet stroke from
    /// these so a committed stroke never shifts.
    public static func quantized(_ points: [StrokePoint]) throws -> [StrokePoint] {
        try decode(encode(points)).points
    }

    // MARK: Byte helpers

    static func pressureByte(_ p: Double?) -> UInt8 {
        guard let p, p.isFinite else { return 128 }
        return UInt8(roundHalfAway(min(max(p, 0), 1) * 255))
    }

    static func tiltByte(_ t: Double) -> UInt8 {
        guard t.isFinite else { return 0 }
        return UInt8(roundHalfAway(min(max(t, 0), 90) / 90 * 255))
    }

    static func azimuthByte(_ a: Double) -> UInt8 {
        guard a.isFinite else { return 0 }
        var n = a.truncatingRemainder(dividingBy: 360)
        if n < 0 { n += 360 }
        return UInt8(roundHalfAway(n / 360 * 256) % 256)
    }

    @inline(__always)
    static func zigzag(_ n: Int64) -> UInt64 { UInt64(bitPattern: (n << 1) ^ (n >> 63)) }

    @inline(__always)
    static func unzigzag(_ u: UInt64) -> Int64 { Int64(bitPattern: (u >> 1) ^ (0 &- (u & 1))) }

    static func writeVarint(_ value: UInt64, into out: inout [UInt8]) {
        var v = value
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    /// LEB128 (at most 10 bytes, no overflow); nil when truncated or malformed.
    static func readVarint(_ bytes: [UInt8], _ pos: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        for i in 0..<10 {
            guard pos < bytes.count else { return nil }
            let b = bytes[pos]
            pos += 1
            if i == 9 && b > 1 { return nil }
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }
}
