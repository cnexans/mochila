import Foundation

/// Advance widths per code point of a static font, from the generated tables (`Generated/FontMetrics.swift`, made by
/// scripts/font-metrics.py from `shared/fonts/`). Ascender and descender come from `hhea` (D10).
public struct FontMetrics: Sendable {
    public let name: String
    public let unitsPerEm: Int
    public let ascender: Int
    public let descender: Int
    let codePoints: [UInt32]
    let advances: [UInt16]

    init(name: String, unitsPerEm: Int, ascender: Int, descender: Int, packed: String) {
        self.name = name
        self.unitsPerEm = unitsPerEm
        self.ascender = ascender
        self.descender = descender
        let data = Data(base64Encoded: packed) ?? Data()
        var cps: [UInt32] = [], advs: [UInt16] = []
        cps.reserveCapacity(data.count / 6)
        advs.reserveCapacity(data.count / 6)
        var i = data.startIndex
        while i + 6 <= data.endIndex {
            cps.append(UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24)
            advs.append(UInt16(data[i + 4]) | UInt16(data[i + 5]) << 8)
            i += 6
        }
        codePoints = cps
        advances = advs
    }

    /// Advance of `cp` in font units, nil when the font has no glyph for it.
    public func advance(_ cp: UInt32) -> Int? {
        var lo = 0, hi = codePoints.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let v = codePoints[mid]
            if v == cp { return Int(advances[mid]) }
            if v < cp { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
    }

    /// A = ascender ÷ unitsPerEm.
    public var ascent: Double { Double(ascender) / Double(unitsPerEm) }
    /// D = |descender| ÷ unitsPerEm.
    public var descent: Double { Double(abs(descender)) / Double(unitsPerEm) }

    public var codePointCount: Int { codePoints.count }
}
