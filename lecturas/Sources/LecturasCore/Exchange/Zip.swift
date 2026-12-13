import Foundation
import Compression
import zlib
import LibretaCore

/// CRC-32 (IEEE 802.3, the zip checksum), through the system zlib.
public struct CRC32: Sendable {
    public private(set) var value: UInt32 = 0

    public init() {}

    public mutating func update(_ data: Data) {
        data.withUnsafeBytes { update(UnsafeRawBufferPointer($0)) }
    }

    public mutating func update(_ buf: UnsafeRawBufferPointer) {
        guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return }
        var p = base
        var left = buf.count
        var c = uLong(value)
        while left > 0 {
            let n = min(left, Int(UInt32.max >> 1))
            c = zlib.crc32(c, p, uInt(n))
            p += n
            left -= n
        }
        value = UInt32(c)
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var c = CRC32()
        c.update(data)
        return c.value
    }
}

/// Writes a classic zip (no zip64) of **stored** entries, deterministically (docs/SPEC.md «`.lecturas`
/// interchange»): DOS time 1980-01-01 00:00, no extra fields, the UTF-8 name flag set, version 2.0, no data
/// descriptors (sizes and CRC are patched into the local header after the data is written). Total size ≤ 4 GiB − 1.
public final class ZipWriter {
    let handle: FileHandle
    let url: URL
    private var central = Data()
    private var count = 0
    private var offset: UInt64 = 0

    static let dosTime: UInt16 = 0
    static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1
    static let maxSize: UInt64 = 0xFFFF_FFFF

    public init(url: URL) throws {
        self.url = url
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent)")
        }
        handle = try FileHandle(forWritingTo: url)
    }

    deinit { try? handle.close() }

    private func write(_ d: Data) throws {
        do { try handle.write(contentsOf: d) } catch {
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
        offset += UInt64(d.count)
        if offset > Self.maxSize { throw LibretaError(.invalid, "El archivo supera 4 GiB, el máximo de un .lecturas") }
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    private func localHeader(name: Data, crc: UInt32, size: UInt32) -> Data {
        var h = Data()
        h += Self.le32(0x0403_4B50) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0)
        h += Self.le16(Self.dosTime) + Self.le16(Self.dosDate) + Self.le32(crc) + Self.le32(size) + Self.le32(size)
        h += Self.le16(UInt16(name.count)) + Self.le16(0) + name
        return h
    }

    private func record(name: Data, crc: UInt32, size: UInt32, headerOffset: UInt64) {
        var c = Data()
        c += Self.le32(0x0201_4B50) + Self.le16(20) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0)
        c += Self.le16(Self.dosTime) + Self.le16(Self.dosDate) + Self.le32(crc) + Self.le32(size) + Self.le32(size)
        c += Self.le16(UInt16(name.count)) + Self.le16(0) + Self.le16(0) + Self.le16(0) + Self.le16(0) + Self.le32(0)
        c += Self.le32(UInt32(headerOffset)) + name
        central += c
        count += 1
    }

    public func add(name: String, data: Data) throws {
        let n = Data(name.utf8)
        let start = offset
        let crc = CRC32.checksum(data)
        guard UInt64(data.count) <= Self.maxSize else { throw LibretaError(.invalid, "Entrada demasiado grande para un .lecturas") }
        try write(localHeader(name: n, crc: crc, size: UInt32(data.count)))
        try write(data)
        record(name: n, crc: crc, size: UInt32(data.count), headerOffset: start)
    }

    /// Adds a file's bytes, streamed in 1 MiB chunks (books up to 2 GiB). `isCancelled` is checked between chunks.
    public func add(name: String, fileAt source: URL, isCancelled: () -> Bool = { false }) throws {
        let n = Data(name.utf8)
        let start = offset
        try write(localHeader(name: n, crc: 0, size: 0))
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: source) } catch {
            throw LibretaError(.io, "No se puede leer \(source.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
        defer { try? input.close() }
        var crc = CRC32()
        var size: UInt64 = 0
        while true {
            if isCancelled() { throw LibretaErrorFactory.cancelled }
            let chunk: Data?
            do { chunk = try input.read(upToCount: 1 << 20) } catch {
                throw LibretaError(.io, "No se puede leer \(source.lastPathComponent): \(SystemErrorText.spanish(error))")
            }
            guard let chunk, !chunk.isEmpty else { break }
            crc.update(chunk)
            size += UInt64(chunk.count)
            try write(chunk)
        }
        guard size <= Self.maxSize else { throw LibretaError(.invalid, "Entrada demasiado grande para un .lecturas") }
        // Patch CRC and sizes into the local header.
        do {
            try handle.seek(toOffset: start + 14)
            try handle.write(contentsOf: Self.le32(crc.value) + Self.le32(UInt32(size)) + Self.le32(UInt32(size)))
            try handle.seekToEnd()
        } catch {
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
        record(name: n, crc: crc.value, size: UInt32(size), headerOffset: start)
    }

    /// Writes the central directory and the end record, flushes and closes.
    public func finish() throws {
        let cdOffset = offset
        try write(central)
        var e = Data()
        e += Self.le32(0x0605_4B50) + Self.le16(0) + Self.le16(0) + Self.le16(UInt16(count)) + Self.le16(UInt16(count))
        e += Self.le32(UInt32(central.count)) + Self.le32(UInt32(cdOffset)) + Self.le16(0)
        try write(e)
        do { try handle.synchronize(); try handle.close() } catch {
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
    }
}

/// Limits of the bounded zip reader (docs/SPEC.md «Security» Zip).
public struct ZipLimits: Hashable, Sendable {
    public var maxEntries = 10_000
    public var maxCentralDirectory = 16 << 20
    /// Uncompressed bytes of one entry (`read`); `extract` of a stored entry takes its own limit.
    public var maxEntryBytes = 256 << 20
    public var maxTotalBytes: UInt64 = 2 << 30
    /// Inflated ÷ compressed bytes per entry, counted while inflating (outputs below `ratioFloor` bytes are free).
    public var maxRatio = 100
    public var ratioFloor = 1 << 20
    public var maxArchiveBytes: UInt64 = 0xFFFF_FFFF

    public init() {}

    public static let epub: ZipLimits = { var l = ZipLimits(); l.maxArchiveBytes = 1 << 30; return l }()
    public static let lecturas = ZipLimits()
}

/// One entry of the central directory.
public struct ZipEntry: Hashable, Sendable {
    public var name: String
    public var method: UInt16
    public var crc: UInt32
    public var compressedSize: UInt64
    public var size: UInt64
    public var headerOffset: UInt64
    /// Index in the central directory (the archive's order).
    public var index: Int
}

/// A bounded reader of classic zip archives (EPUB, `.lecturas`), docs/SPEC.md «Security» Zip: ≤ 10 000 entries,
/// central directory ≤ 16 MiB, entry ≤ 256 MiB, total ≤ 2 GiB, deflate ratio ≤ 100:1 counted while inflating, only
/// stored and deflate, no encryption, no multi-disk, no zip64, no duplicate names (NFC, case-insensitive), CRC-32
/// checked, names UTF-8 without NUL, absolute paths, drive letters, `\` or `..` segments, ≤ 1024 bytes. Names are
/// never used as file system paths.
public final class ZipReader {
    public let url: URL
    public let entries: [ZipEntry]
    public let limits: ZipLimits
    let handle: FileHandle
    let fileSize: UInt64
    private var byName: [String: Int] = [:]

    public init(url: URL, limits: ZipLimits = ZipLimits(), what: String = "El archivo") throws {
        self.url = url
        self.limits = limits
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw LibretaError(.io, "No se puede leer \(url.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
        fileSize = (try? handle.seekToEnd()) ?? 0
        func bad(_ m: String) -> LibretaError { LibretaError(.invalid, "\(what) no es un zip válido: \(m)") }
        guard fileSize >= 22 else { throw bad("demasiado corto") }
        guard fileSize <= limits.maxArchiveBytes else { throw LibretaError(.invalid, "\(what) es demasiado grande") }
        // End of central directory: search the last 65 557 bytes.
        let tailLen = min(fileSize, 65_557)
        let tail = try Self.read(handle, at: fileSize - tailLen, count: Int(tailLen))
        var eocd: Int?
        if tail.count >= 22 {
            var k = tail.count - 22
            while k >= 0 {
                if tail[k] == 0x50, tail[k + 1] == 0x4B, tail[k + 2] == 0x05, tail[k + 3] == 0x06 { eocd = k; break }
                k -= 1
            }
        }
        guard let e = eocd else { throw bad("falta el directorio central") }
        if e >= 20, Self.u32(tail, e - 20) == 0x0706_4B50 { throw bad("zip64 no admitido") }
        let disk = Self.u16(tail, e + 4), cdDisk = Self.u16(tail, e + 6)
        let n = Int(Self.u16(tail, e + 10))
        let cdSize = UInt64(Self.u32(tail, e + 12)), cdOffset = UInt64(Self.u32(tail, e + 16))
        guard disk == 0, cdDisk == 0, Self.u16(tail, e + 8) == UInt16(n) else { throw bad("archivos en varios discos no admitidos") }
        if n == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw bad("zip64 no admitido") }
        guard n <= limits.maxEntries else { throw LibretaError(.invalid, "\(what) tiene más de \(limits.maxEntries) entradas") }
        guard cdSize <= UInt64(limits.maxCentralDirectory) else { throw bad("directorio central demasiado grande") }
        guard cdOffset + cdSize <= fileSize else { throw bad("directorio central fuera del archivo") }
        let cd = try Self.read(handle, at: cdOffset, count: Int(cdSize))
        var list: [ZipEntry] = []
        var seen = Set<String>()
        var p = 0
        var total: UInt64 = 0
        for index in 0..<n {
            guard p + 46 <= cd.count, Self.u32(cd, p) == 0x0201_4B50 else { throw bad("entrada \(index) dañada") }
            let flags = Self.u16(cd, p + 8), method = Self.u16(cd, p + 10)
            let crc = Self.u32(cd, p + 16)
            let csize = UInt64(Self.u32(cd, p + 20)), usize = UInt64(Self.u32(cd, p + 24))
            let nameLen = Int(Self.u16(cd, p + 28)), extraLen = Int(Self.u16(cd, p + 30)), commentLen = Int(Self.u16(cd, p + 32))
            let diskStart = Self.u16(cd, p + 34)
            let off = UInt64(Self.u32(cd, p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= cd.count else { throw bad("entrada \(index) dañada") }
            guard diskStart == 0 else { throw bad("archivos en varios discos no admitidos") }
            if flags & 0x0001 != 0 || flags & 0x0040 != 0 { throw LibretaError(.invalid, "\(what) tiene entradas cifradas") }
            guard method == 0 || method == 8 else { throw bad("método de compresión \(method) no admitido") }
            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF || off == 0xFFFF_FFFF { throw bad("zip64 no admitido") }
            guard nameLen <= 1024 else { throw bad("nombre de entrada demasiado largo") }
            let nameBytes = cd[(p + 46)..<(p + 46 + nameLen)]
            guard let name = String(bytes: nameBytes, encoding: .utf8) else { throw bad("nombre de entrada no es UTF-8") }
            try Self.validateName(name, bad: bad)
            let key = TextKey.lower(name.precomposedStringWithCanonicalMapping)
            guard seen.insert(key).inserted else { throw bad("nombre repetido «\(name)»") }
            guard off < fileSize else { throw bad("entrada «\(name)» fuera del archivo") }
            if method == 0 && csize != usize { throw bad("entrada «\(name)» con tamaños distintos") }
            total += usize
            guard total <= limits.maxTotalBytes else { throw LibretaError(.invalid, "\(what) descomprimido supera el máximo") }
            list.append(ZipEntry(name: name, method: method, crc: crc, compressedSize: csize, size: usize, headerOffset: off, index: index))
            p += 46 + nameLen + extraLen + commentLen
        }
        entries = list
        for (k, e) in list.enumerated() { byName[e.name] = k }
    }

    deinit { try? handle.close() }

    static func validateName(_ name: String, bad: (String) -> LibretaError) throws {
        guard !name.isEmpty, !name.unicodeScalars.contains("\0") else { throw bad("nombre de entrada vacío o con NUL") }
        guard !name.hasPrefix("/"), !name.contains("\\") else { throw bad("ruta no permitida «\(name)»") }
        let scalars = Array(name.unicodeScalars)
        if scalars.count >= 2, scalars[1] == ":", scalars[0].properties.isAlphabetic { throw bad("ruta no permitida «\(name)»") }
        var depth = 0
        for seg in name.split(separator: "/", omittingEmptySubsequences: false) {
            if seg == ".." { depth -= 1; if depth < 0 { throw bad("ruta no permitida «\(name)»") } }
            else if seg != "." && !seg.isEmpty { depth += 1 }
            if seg == ".." { throw bad("ruta no permitida «\(name)»") }
        }
    }

    public func entry(_ name: String) -> ZipEntry? { byName[name].map { entries[$0] } }

    /// Case-insensitive lookup (EPUB hrefs written with another case).
    public func entry(caseInsensitive name: String) -> ZipEntry? {
        if let e = entry(name) { return e }
        let key = TextKey.lower(name.precomposedStringWithCanonicalMapping)
        return entries.first { TextKey.lower($0.name.precomposedStringWithCanonicalMapping) == key }
    }

    static func u16(_ d: Data, _ i: Int) -> UInt16 {
        let b = d.startIndex + i
        return UInt16(d[b]) | UInt16(d[b + 1]) << 8
    }

    static func u32(_ d: Data, _ i: Int) -> UInt32 {
        let b = d.startIndex + i
        return UInt32(d[b]) | UInt32(d[b + 1]) << 8 | UInt32(d[b + 2]) << 16 | UInt32(d[b + 3]) << 24
    }

    static func read(_ h: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        do {
            try h.seek(toOffset: offset)
            let d = try h.read(upToCount: count) ?? Data()
            guard d.count == count else { throw LibretaError(.invalid, "El zip está truncado") }
            return d
        } catch let e as LibretaError { throw e } catch {
            throw LibretaError(.io, "No se puede leer el zip: \(SystemErrorText.spanish(error))")
        }
    }

    /// Offset of the entry's data (after its local header).
    func dataOffset(_ e: ZipEntry) throws -> UInt64 {
        let h = try Self.read(handle, at: e.headerOffset, count: 30)
        guard Self.u32(h, 0) == 0x0403_4B50 else { throw LibretaError(.invalid, "El zip tiene una entrada dañada («\(e.name)»)") }
        if Self.u16(h, 6) & 0x0001 != 0 { throw LibretaError(.invalid, "El zip tiene entradas cifradas") }
        let start = e.headerOffset + 30 + UInt64(Self.u16(h, 26)) + UInt64(Self.u16(h, 28))
        guard start + e.compressedSize <= fileSize else { throw LibretaError(.invalid, "El zip está truncado («\(e.name)»)") }
        return start
    }

    /// The entry's bytes (≤ `maxBytes`, default `limits.maxEntryBytes`), inflated and CRC-checked.
    public func read(_ e: ZipEntry, maxBytes: Int? = nil) throws -> Data {
        let cap = maxBytes ?? limits.maxEntryBytes
        guard e.size <= UInt64(cap) else { throw LibretaError(.invalid, "La entrada «\(e.name)» es demasiado grande") }
        var out = Data()
        out.reserveCapacity(Int(e.size))
        try stream(e, maxBytes: UInt64(cap)) { out.append($0) }
        return out
    }

    public func read(_ name: String, maxBytes: Int? = nil) throws -> Data? {
        guard let e = entry(name) else { return nil }
        return try read(e, maxBytes: maxBytes)
    }

    /// Streams the entry's bytes to `sink` in chunks; enforces `maxBytes`, the ratio and the CRC.
    public func stream(_ e: ZipEntry, maxBytes: UInt64, isCancelled: () -> Bool = { false }, _ sink: (Data) throws -> Void) throws {
        let start = try dataOffset(e)
        try handle.seek(toOffset: start)
        var crc = CRC32()
        var produced: UInt64 = 0
        let tooBig = LibretaError(.invalid, "La entrada «\(e.name)» es demasiado grande")
        if e.method == 0 {
            var left = e.compressedSize
            while left > 0 {
                if isCancelled() { throw LibretaErrorFactory.cancelled }
                let n = Int(min(left, 1 << 20))
                guard let chunk = try handle.read(upToCount: n), chunk.count == n else { throw LibretaError(.invalid, "El zip está truncado") }
                produced += UInt64(n)
                guard produced <= maxBytes else { throw tooBig }
                crc.update(chunk)
                try sink(chunk)
                left -= UInt64(n)
            }
        } else {
            try inflate(e, maxBytes: maxBytes, crc: &crc, produced: &produced, isCancelled: isCancelled, sink)
        }
        guard produced == e.size else { throw LibretaError(.invalid, "La entrada «\(e.name)» no tiene el tamaño declarado") }
        guard crc.value == e.crc else { throw LibretaError(.invalid, "La entrada «\(e.name)» está dañada (CRC)") }
    }

    private func inflate(_ e: ZipEntry, maxBytes: UInt64, crc: inout CRC32, produced: inout UInt64, isCancelled: () -> Bool,
                         _ sink: (Data) throws -> Void) throws {
        let ratioCap = max(UInt64(limits.ratioFloor), e.compressedSize.multipliedReportingOverflow(by: UInt64(limits.maxRatio)).partialValue)
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw LibretaError(.io, "No se puede descomprimir")
        }
        defer { compression_stream_destroy(stream) }
        let outCap = 1 << 18
        let outBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: outCap)
        defer { outBuf.deallocate() }
        var left = e.compressedSize
        var input = Data()
        var finished = false
        while !finished {
            if isCancelled() { throw LibretaErrorFactory.cancelled }
            if input.isEmpty && left > 0 {
                let n = Int(min(left, 1 << 18))
                guard let chunk = try handle.read(upToCount: n), chunk.count == n else { throw LibretaError(.invalid, "El zip está truncado") }
                input = chunk
                left -= UInt64(n)
            }
            let flags = left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            var status: compression_status = COMPRESSION_STATUS_OK
            let consumed: Int = input.withUnsafeBytes { raw in
                let base = raw.bindMemory(to: UInt8.self).baseAddress
                stream.pointee.src_ptr = base ?? UnsafePointer(outBuf)
                stream.pointee.src_size = input.count
                stream.pointee.dst_ptr = outBuf
                stream.pointee.dst_size = outCap
                status = compression_stream_process(stream, flags)
                return input.count - stream.pointee.src_size
            }
            input.removeFirst(consumed)
            let n = outCap - stream.pointee.dst_size
            if n > 0 {
                produced += UInt64(n)
                guard produced <= maxBytes, produced <= e.size else { throw LibretaError(.invalid, "La entrada «\(e.name)» es demasiado grande") }
                guard produced <= ratioCap else { throw LibretaError(.invalid, "La entrada «\(e.name)» se descomprime demasiado (posible bomba zip)") }
                let chunk = Data(bytes: outBuf, count: n)
                crc.update(chunk)
                try sink(chunk)
            }
            switch status {
            case COMPRESSION_STATUS_END: finished = true
            case COMPRESSION_STATUS_OK:
                if n == 0 && consumed == 0 && input.isEmpty && left == 0 { throw LibretaError(.invalid, "La entrada «\(e.name)» está truncada") }
            default: throw LibretaError(.invalid, "La entrada «\(e.name)» está dañada")
            }
        }
    }
}
