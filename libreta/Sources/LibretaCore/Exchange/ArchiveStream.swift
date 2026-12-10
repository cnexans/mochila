import Foundation
import CryptoKit

// Streaming `.libreta` reading and writing (docs/CORE_API.md "Exchange"). An archive can carry assets of up to
// 500 MB each in a file of up to 1 GiB, so neither direction may hold the whole file, its base64 text or every
// decoded asset in memory:
//
// - Reading parses the JSON strictly (the rules of `JSONParser`) from a stream. The `data` string of each object of
//   the root `assets` array is never materialized: its text is base64-decoded on the fly into a temporary file
//   while being hashed (sha256) and checked for canonical form. Each object of the root `elements` array is parsed
//   on its own and spooled to a temporary file as one line of canonical JSON (`ArchiveElementSpool`), so a
//   notebook with hundreds of thousands of strokes never sits in memory as a whole; the importer reads the spool
//   back one element at a time. Everything else becomes `JSONValue` as usual.
// - Writing produces exactly `CanonicalJSON.data(root)` of the archive, piece by piece: the root keys are written
//   in canonical order and each asset's base64 is encoded from its file in chunks.
//
// The Kotlin core (`ArchiveStream.kt`) implements the same rules; conformance and the cross-platform tests compare
// bytes.

/// Failure of the streamed JSON grammar (the importer reports it as "no es JSON válido").
struct ArchiveJSONError: Error {
    let detail: String
}

/// A carried asset's `data`, decoded while reading.
struct CarriedAssetData {
    /// Temporary file with the decoded bytes (complete only when `canonical && !tooLarge`).
    let file: URL
    /// UTF-8 length of the base64 text.
    let textLength: Int
    /// The text was canonical base64 (padded, standard alphabet, no whitespace).
    let canonical: Bool
    /// The text was longer than the cap for one asset (decoding stopped).
    let tooLarge: Bool
    /// Decoded bytes.
    let byteCount: Int
    /// Lowercase hex sha256 of the decoded bytes.
    let sha256: String
}

/// Buffered reader over an `InputStream`, with a total byte cap.
final class ArchiveInput {
    private let stream: InputStream
    private let buffer: UnsafeMutablePointer<UInt8>
    private let capacity = 1 << 16
    var pos = 0
    var count = 0
    private var consumedBefore = 0
    private let maxBytes: Int

    init(stream: InputStream, maxBytes: Int) {
        self.stream = stream
        self.maxBytes = maxBytes
        buffer = .allocate(capacity: capacity)
        stream.open()
    }

    deinit {
        stream.close()
        buffer.deallocate()
    }

    /// Byte offset of the next byte.
    var offset: Int { consumedBefore + pos }

    /// Refills the buffer when empty; false at the end of the input.
    @inline(__always)
    func ensure() throws -> Bool {
        if pos < count { return true }
        consumedBefore += count
        pos = 0
        count = 0
        let n = stream.read(buffer, maxLength: capacity)
        if n < 0 {
            throw LibretaError(.io, "No se puede leer el archivo .libreta: \(stream.streamError?.localizedDescription ?? "error de lectura")")
        }
        count = n
        if consumedBefore + count > maxBytes {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        return n > 0
    }

    @inline(__always)
    func peek() throws -> UInt8? {
        guard try ensure() else { return nil }
        return buffer[pos]
    }

    @inline(__always)
    func advance() { pos += 1 }

    /// The buffered bytes from the current position (at least one unless at the end).
    func available() throws -> UnsafeBufferPointer<UInt8> {
        guard try ensure() else { return UnsafeBufferPointer(start: buffer, count: 0) }
        return UnsafeBufferPointer(start: buffer + pos, count: count - pos)
    }
}

/// Base64 → temporary file, with sha256, canonical-form check and UTF-8 validation of the text.
final class CarriedAssetSink {
    let file: URL
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var out: [UInt8] = []
    private let maxTextLength: Int
    private(set) var textLength = 0
    private var canonical = true
    private var tooLarge = false
    private var padding = 0
    private var quad: UInt32 = 0
    private var quadCount = 0
    private var byteCount = 0
    private var utf8 = UTF8Validator()

    static let alphabet: [UInt8] = {
        var t = [UInt8](repeating: 0xFF, count: 256)
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() { t[Int(c)] = UInt8(i) }
        return t
    }()

    init(file: URL, maxTextLength: Int) throws {
        self.file = file
        self.maxTextLength = maxTextLength
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let h = FileHandle(forWritingAtPath: file.path) else {
            throw LibretaError(.io, "No se puede crear un archivo temporal para importar")
        }
        handle = h
        out.reserveCapacity(1 << 16)
    }

    deinit { try? handle?.close() }

    func write(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        let table = Self.alphabet
        for b in bytes {
            if b >= 0x80 || utf8.pending {
                guard utf8.accept(b) else { throw ArchiveJSONError(detail: "UTF-8 no válido") }
            }
            textLength += 1
            guard canonical, !tooLarge else { continue }
            if textLength > maxTextLength {
                tooLarge = true
                continue
            }
            if b == UInt8(ascii: "=") {
                padding += 1
                if padding > 2 { canonical = false }
                continue
            }
            let v = table[Int(b)]
            if padding > 0 || v == 0xFF { canonical = false; continue }
            quad = quad << 6 | UInt32(v)
            quadCount += 1
            if quadCount == 4 {
                out.append(UInt8(truncatingIfNeeded: quad >> 16))
                out.append(UInt8(truncatingIfNeeded: quad >> 8))
                out.append(UInt8(truncatingIfNeeded: quad))
                quad = 0
                quadCount = 0
                if out.count >= 1 << 16 { try flush() }
            }
        }
    }

    private func flush() throws {
        guard !out.isEmpty else { return }
        out.withUnsafeBufferPointer { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        byteCount += out.count
        do { try handle?.write(contentsOf: out) } catch {
            throw LibretaError(.io, "No se puede escribir un archivo temporal para importar: \(error.localizedDescription)")
        }
        out.removeAll(keepingCapacity: true)
    }

    func finish() throws -> CarriedAssetData {
        guard !utf8.pending else { throw ArchiveJSONError(detail: "UTF-8 no válido") }
        if textLength % 4 != 0 { canonical = false }
        if canonical && !tooLarge {
            // The last quantum: 2 pads → 2 characters (1 byte), 1 pad → 3 characters (2 bytes).
            if padding == 2, quadCount == 2 {
                out.append(UInt8(truncatingIfNeeded: quad >> 4))
            } else if padding == 1, quadCount == 3 {
                out.append(UInt8(truncatingIfNeeded: quad >> 10))
                out.append(UInt8(truncatingIfNeeded: quad >> 2))
            } else if padding != 0 || quadCount != 0 {
                canonical = false
            }
        }
        if canonical && !tooLarge { try flush() }
        try? handle?.close()
        handle = nil
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return CarriedAssetData(file: file, textLength: textLength, canonical: canonical, tooLarge: tooLarge,
                                byteCount: canonical && !tooLarge ? byteCount : 0, sha256: digest)
    }
}

/// Incremental strict UTF-8 validation (RFC 3629: no overlongs, no surrogates, ≤ U+10FFFF).
struct UTF8Validator {
    private var need = 0
    private var lower: UInt8 = 0x80
    private var upper: UInt8 = 0xBF

    var pending: Bool { need > 0 }

    mutating func accept(_ b: UInt8) -> Bool {
        if need == 0 {
            switch b {
            case 0x00...0x7F: return true
            case 0xC2...0xDF: need = 1
            case 0xE0: need = 2; lower = 0xA0
            case 0xE1...0xEC, 0xEE...0xEF: need = 2
            case 0xED: need = 2; upper = 0x9F
            case 0xF0: need = 3; lower = 0x90
            case 0xF1...0xF3: need = 3
            case 0xF4: need = 3; upper = 0x8F
            default: return false
            }
            return true
        }
        guard b >= lower, b <= upper else { return false }
        lower = 0x80
        upper = 0xBF
        need -= 1
        return true
    }
}

/// Strict streaming JSON parser for `.libreta` files (same grammar and limits as `JSONParser`).
final class ArchiveJSONParser {
    private enum Context { case root, assets, asset(Int), elements, other }

    private let input: ArchiveInput
    private let tempDirectory: URL
    private let maxAssetTextLength: Int
    /// Decoded `data` of `assets[i]` (when it is a string).
    private(set) var carried: [Int: CarriedAssetData] = [:]
    /// The objects of the root `elements` array (when it is an array; the parsed document then holds an empty
    /// array in its place).
    let elements: ArchiveElementSpool

    init(input: ArchiveInput, tempDirectory: URL, maxAssetTextLength: Int) throws {
        self.input = input
        self.tempDirectory = tempDirectory
        self.maxAssetTextLength = maxAssetTextLength
        elements = try ArchiveElementSpool(file: tempDirectory.appendingPathComponent("elements.jsonl"))
    }

    private func fail(_ what: String) -> ArchiveJSONError {
        ArchiveJSONError(detail: "\(what) (byte \(input.offset))")
    }

    func parseDocument() throws -> JSONValue {
        try skipWhitespace()
        let v = try value(depth: 0, context: .root)
        try skipWhitespace()
        guard try input.peek() == nil else { throw fail("contenido sobrante") }
        return v
    }

    private func skipWhitespace() throws {
        while let b = try input.peek(), b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { input.advance() }
    }

    private func expect(_ b: UInt8, _ what: String) throws {
        guard try input.peek() == b else { throw fail(what) }
        input.advance()
    }

    private func value(depth: Int, context: Context) throws -> JSONValue {
        guard depth < JSONParser.maxDepth else { throw fail("anidamiento excesivo") }
        guard let b = try input.peek() else { throw fail("fin inesperado") }
        switch b {
        case UInt8(ascii: "{"): return try object(depth: depth, context: context)
        case UInt8(ascii: "["): return try array(depth: depth, context: context)
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): try literal("true"); return .bool(true)
        case UInt8(ascii: "f"): try literal("false"); return .bool(false)
        case UInt8(ascii: "n"): try literal("null"); return .null
        default: return .number(try number())
        }
    }

    private func literal(_ word: String) throws {
        for b in word.utf8 { try expect(b, "literal no válido") }
    }

    private func object(depth: Int, context: Context) throws -> JSONValue {
        input.advance()
        var out: [String: JSONValue] = [:]
        try skipWhitespace()
        if try input.peek() == UInt8(ascii: "}") { input.advance(); return .object(out) }
        while true {
            try skipWhitespace()
            guard try input.peek() == UInt8(ascii: "\"") else { throw fail("se esperaba una clave") }
            let key = try string()
            try skipWhitespace()
            try expect(UInt8(ascii: ":"), "se esperaba ':'")
            try skipWhitespace()
            let v: JSONValue
            if case .asset(let index) = context, key == "data", try input.peek() == UInt8(ascii: "\"") {
                // The asset bytes: decoded into a file, never kept as text.
                let sink = try CarriedAssetSink(file: tempDirectory.appendingPathComponent("asset-\(index)"),
                                                maxTextLength: maxAssetTextLength)
                input.advance()
                try readStringBody { try sink.write($0) }
                carried[index] = try sink.finish()
                v = .string("")
            } else {
                var child = Context.other
                if case .root = context {
                    if key == "assets" { child = .assets } else if key == "elements" { child = .elements }
                }
                v = try value(depth: depth + 1, context: child)
            }
            guard out[key] == nil else { throw fail("clave repetida \"\(key)\"") }
            out[key] = v
            try skipWhitespace()
            guard let b = try input.peek() else { throw fail("fin inesperado") }
            input.advance()
            if b == UInt8(ascii: ",") { continue }
            if b == UInt8(ascii: "}") { return .object(out) }
            throw fail("se esperaba ',' o '}'")
        }
    }

    private func array(depth: Int, context: Context) throws -> JSONValue {
        input.advance()
        var out: [JSONValue] = []
        try skipWhitespace()
        if try input.peek() == UInt8(ascii: "]") { input.advance(); return .array(out) }
        while true {
            try skipWhitespace()
            if case .elements = context {
                // One element at a time: parsed, spooled, dropped.
                try elements.append(try value(depth: depth + 1, context: .other))
            } else {
                let child: Context
                if case .assets = context { child = .asset(out.count) } else { child = .other }
                out.append(try value(depth: depth + 1, context: child))
            }
            try skipWhitespace()
            guard let b = try input.peek() else { throw fail("fin inesperado") }
            input.advance()
            if b == UInt8(ascii: ",") { continue }
            if b == UInt8(ascii: "]") { return .array(out) }
            throw fail("se esperaba ',' o ']'")
        }
    }

    private func string() throws -> String {
        input.advance()
        var buf: [UInt8] = []
        try readStringBody { buf.append(contentsOf: $0) }
        // Validated, then decoded keeping every scalar (`String(bytes:encoding:)` drops a leading U+FEFF).
        guard let s = JSONParser.strictUTF8(buf) else { throw fail("UTF-8 no válido") }
        return s
    }

    private func hex4() throws -> UInt32 {
        var v: UInt32 = 0
        for _ in 0..<4 {
            guard let b = try input.peek() else { throw fail("escape \\u incompleto") }
            let d: UInt32
            switch b {
            case 0x30...0x39: d = UInt32(b - 0x30)
            case 0x41...0x46: d = UInt32(b - 0x41 + 10)
            case 0x61...0x66: d = UInt32(b - 0x61 + 10)
            default: throw fail("escape \\u no válido")
            }
            v = v * 16 + d
            input.advance()
        }
        return v
    }

    /// The body of a string after its opening quote, unescaped, in runs (`emit` may be called many times).
    private func readStringBody(_ emit: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        while true {
            let chunk = try input.available()
            guard !chunk.isEmpty else { throw fail("texto sin cerrar") }
            var n = 0
            while n < chunk.count {
                let b = chunk[n]
                if b == UInt8(ascii: "\"") || b == UInt8(ascii: "\\") || b < 0x20 { break }
                n += 1
            }
            if n > 0 {
                try emit(UnsafeBufferPointer(rebasing: chunk[0..<n]))
                input.pos += n
                continue
            }
            let b = chunk[0]
            input.advance()
            if b == UInt8(ascii: "\"") { return }
            if b < 0x20 { throw fail("carácter de control en un texto") }
            guard let e = try input.peek() else { throw fail("escape incompleto") }
            input.advance()
            var bytes: [UInt8]
            switch e {
            case UInt8(ascii: "\""): bytes = [0x22]
            case UInt8(ascii: "\\"): bytes = [0x5C]
            case UInt8(ascii: "/"): bytes = [0x2F]
            case UInt8(ascii: "b"): bytes = [0x08]
            case UInt8(ascii: "f"): bytes = [0x0C]
            case UInt8(ascii: "n"): bytes = [0x0A]
            case UInt8(ascii: "r"): bytes = [0x0D]
            case UInt8(ascii: "t"): bytes = [0x09]
            case UInt8(ascii: "u"):
                var scalar = try hex4()
                if (0xD800...0xDBFF).contains(scalar) {
                    try expect(UInt8(ascii: "\\"), "sustituto UTF-16 suelto")
                    try expect(UInt8(ascii: "u"), "sustituto UTF-16 suelto")
                    let low = try hex4()
                    guard (0xDC00...0xDFFF).contains(low) else { throw fail("sustituto UTF-16 suelto") }
                    scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                } else if (0xDC00...0xDFFF).contains(scalar) {
                    throw fail("sustituto UTF-16 suelto")
                }
                guard let u = Unicode.Scalar(scalar) else { throw fail("escape \\u no válido") }
                bytes = Array(String(Character(u)).utf8)
            default:
                throw fail("escape no válido")
            }
            try bytes.withUnsafeBufferPointer { try emit($0) }
        }
    }

    private func number() throws -> Double {
        var text: [UInt8] = []
        func digits() throws -> Int {
            var n = 0
            while let b = try input.peek(), (0x30...0x39).contains(b) { text.append(b); input.advance(); n += 1 }
            return n
        }
        if try input.peek() == UInt8(ascii: "-") { text.append(UInt8(ascii: "-")); input.advance() }
        guard let first = try input.peek() else { throw fail("número no válido") }
        if first == UInt8(ascii: "0") {
            text.append(first)
            input.advance()
        } else if (0x31...0x39).contains(first) {
            _ = try digits()
        } else {
            throw fail("valor no válido")
        }
        if try input.peek() == UInt8(ascii: ".") {
            text.append(UInt8(ascii: "."))
            input.advance()
            guard try digits() > 0 else { throw fail("número no válido") }
        }
        if let e = try input.peek(), e == UInt8(ascii: "e") || e == UInt8(ascii: "E") {
            text.append(e)
            input.advance()
            if let s = try input.peek(), s == UInt8(ascii: "+") || s == UInt8(ascii: "-") { text.append(s); input.advance() }
            guard try digits() > 0 else { throw fail("número no válido") }
        }
        guard let d = Double(String(decoding: text, as: UTF8.self)), d.isFinite else { throw fail("número fuera de rango") }
        return d == 0 ? 0 : d
    }
}

/// The elements of an archive being imported, one canonical JSON object per line of a temporary file (canonical
/// JSON escapes every control character, so a line never contains a raw newline). Writing is buffered; reading
/// parses one line at a time, so memory holds one element whatever the size of the archive.
final class ArchiveElementSpool {
    let file: URL
    private var handle: FileHandle?
    private var buffer: [UInt8] = []
    private(set) var count = 0

    init(file: URL) throws {
        self.file = file
        try reset()
    }

    deinit { try? handle?.close() }

    /// Starts over (a duplicate `elements` key is refused by the parser anyway, but never mixes two arrays).
    func reset() throws {
        try? handle?.close()
        guard FileManager.default.createFile(atPath: file.path, contents: nil),
              let h = FileHandle(forWritingAtPath: file.path) else {
            throw LibretaError(.io, "No se puede crear un archivo temporal para importar")
        }
        handle = h
        buffer.removeAll(keepingCapacity: true)
        count = 0
    }

    func append(_ value: JSONValue) throws {
        CanonicalJSON.write(value, into: &buffer)
        buffer.append(0x0A)
        count += 1
        if buffer.count >= 1 << 20 { try flush() }
    }

    private func flush() throws {
        guard !buffer.isEmpty, let handle else { return }
        do { try autoreleasepool { try handle.write(contentsOf: buffer) } } catch {
            throw LibretaError(.io, "No se puede escribir un archivo temporal para importar: \(error.localizedDescription)")
        }
        buffer.removeAll(keepingCapacity: true)
    }

    /// Calls `body` with each element (index, value) in file order.
    func forEach(_ body: (Int, JSONValue) throws -> Void) throws {
        try flush()
        guard let stream = InputStream(url: file) else {
            throw LibretaError(.io, "No se puede leer un archivo temporal de la importación")
        }
        stream.open()
        defer { stream.close() }
        let capacity = 1 << 16
        let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { chunk.deallocate() }
        var line: [UInt8] = []
        var index = 0
        while true {
            let n = stream.read(chunk, maxLength: capacity)
            if n < 0 { throw LibretaError(.io, "No se puede leer un archivo temporal de la importación") }
            if n == 0 { break }
            var start = 0
            for k in 0..<n where chunk[k] == 0x0A {
                line.append(contentsOf: UnsafeBufferPointer(start: chunk + start, count: k - start))
                try autoreleasepool {
                    let v = try line.withUnsafeBufferPointer { try JSONParser.parse($0) }
                    try body(index, v)
                }
                index += 1
                line.removeAll(keepingCapacity: line.capacity <= 1 << 20)
                start = k + 1
            }
            line.append(contentsOf: UnsafeBufferPointer(start: chunk + start, count: n - start))
        }
        guard line.isEmpty, index == count else {
            throw LibretaError(.io, "Un archivo temporal de la importación está dañado")
        }
    }
}

/// Destination of a streamed export.
protocol ArchiveOutput: AnyObject {
    func write(_ data: Data) throws
}

final class DataArchiveOutput: ArchiveOutput {
    var data = Data()
    func write(_ d: Data) throws { data.append(d) }
}

final class FileArchiveOutput: ArchiveOutput {
    let handle: FileHandle
    private var buffer = Data()
    init(handle: FileHandle) { self.handle = handle }
    func write(_ d: Data) throws {
        buffer.append(d)
        if buffer.count >= 1 << 20 { try flush() }
    }
    func flush() throws {
        guard !buffer.isEmpty else { return }
        do { try handle.write(contentsOf: buffer) } catch {
            throw LibretaError(.io, "No se puede escribir el archivo .libreta: \(error.localizedDescription)")
        }
        buffer.removeAll(keepingCapacity: true)
    }
}
