import Foundation
import zlib

/// The cross-reference structure of a PDF file read from its bytes (docs/SPEC.md «Core additions for Lecturas», A10):
/// the newest trailer, the last `startxref`, the kind of the last cross-reference section, and per page (document
/// order) its object number, generation, decoded dictionary and existing `/Annots`. Used by Lecturas' annotated-PDF
/// writer, which appends an incremental update.
///
/// Bounded: ≤ 64 cross-reference sections (`/Prev` cycles cut), ≤ 10 000 pages, page tree depth ≤ 64, object
/// nesting ≤ 64, object streams ≤ 16 MiB decoded (Flate only, PNG predictors), ≤ 4 000 000 xref entries.
/// `verified` is false when any offset used does not point at `n g obj` with the expected numbers, a section is
/// missing or broken, or the page tree could not be walked completely: callers must then not write an incremental
/// update (Lecturas redraws the document instead). Throws only when the bytes are not a PDF at all.
public struct PDFObjectIndex: Sendable {
    public enum SectionKind: String, Hashable, Sendable {
        /// A classic `xref` table.
        case table
        /// A cross-reference stream (`/Type /XRef`).
        case stream
        /// A table whose trailer has `/XRefStm`.
        case hybrid
    }

    public struct PageEntry: Hashable, Sendable {
        public var number: Int
        public var generation: Int
        /// The page dictionary as stored (keys in source order).
        public var dictionary: PDFDictionary
        /// The existing annotations: the `/Annots` array (an indirect array is read and inlined).
        public var annots: [PDFObject]
        /// Effective (inherited) boxes and rotation.
        public var mediaBox: [Double]
        public var cropBox: [Double]
        /// 0, 90, 180 or 270.
        public var rotate: Int
    }

    public var trailer: PDFDictionary
    /// Highest object number + 1 over every section (the trailer's `/Size`, or more when a section uses more).
    public var size: Int
    public var startxref: Int
    public var lastSection: SectionKind
    public var pages: [PageEntry]
    public var verified: Bool
    /// Why `verified` is false (diagnostics, tests).
    public var problems: [String]

    public var hasEncryption: Bool { trailer["Encrypt"] != nil }

    public static let maxSections = 64
    public static let maxPages = 10_000
    public static let maxDepth = 64
    public static let maxObjectStreamBytes = 16 << 20
    public static let maxXRefEntries = 4_000_000

    public static func read(data: Data) throws -> PDFObjectIndex {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes.starts(with: Array("%PDF-".utf8)) || firstIndex(of: Array("%PDF-".utf8), in: bytes, from: 0, limit: 1024) != nil else {
            throw LibretaError(.invalid, "El archivo no es un PDF")
        }
        var reader = Reader(bytes: bytes)
        return reader.run()
    }

    static func firstIndex(of needle: [UInt8], in hay: [UInt8], from: Int, limit: Int) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        let end = min(hay.count - needle.count, from + limit)
        var i = from
        while i <= end {
            if hay[i] == needle[0] && Array(hay[i..<i + needle.count]) == needle { return i }
            i += 1
        }
        return nil
    }

    // MARK: - Reader

    enum XRefEntry: Hashable {
        case free
        case offset(Int, generation: Int)
        case compressed(stream: Int, index: Int)
    }

    struct Reader {
        let bytes: [UInt8]
        var lexer: PDFLexer
        var xref: [Int: XRefEntry] = [:]
        var problems: [String] = []
        var objectStreams: [Int: (first: Int, offsets: [Int: Int], data: [UInt8])] = [:]
        var resolving = Set<Int>()

        init(bytes: [UInt8]) {
            self.bytes = bytes
            lexer = PDFLexer(bytes: bytes)
        }

        mutating func fail(_ s: String) { if problems.count < 50 { problems.append(s) } }

        mutating func run() -> PDFObjectIndex {
            var trailer = PDFDictionary()
            var kind = SectionKind.table
            let start = findStartXRef()
            var size = 0
            if let start {
                var offset: Int? = start
                var seen = Set<Int>()
                var first = true
                while let o = offset {
                    guard seen.insert(o).inserted, seen.count <= PDFObjectIndex.maxSections else {
                        fail("cadena /Prev con ciclos o demasiado larga"); break
                    }
                    guard let section = readSection(at: o) else { fail("sección xref rota en \(o)"); break }
                    if first {
                        trailer = section.trailer
                        kind = section.kind
                        first = false
                    }
                    size = max(size, section.trailer["Size"]?.intValue ?? 0)
                    offset = section.trailer["Prev"]?.intValue
                }
            } else {
                fail("falta startxref")
            }
            size = max(size, (xref.keys.max() ?? -1) + 1)
            var pages: [PageEntry] = []
            if problems.isEmpty { pages = readPages(root: trailer["Root"]) }
            return PDFObjectIndex(trailer: trailer, size: size, startxref: start ?? 0, lastSection: kind, pages: pages,
                                  verified: problems.isEmpty && !pages.isEmpty, problems: problems)
        }

        func findStartXRef() -> Int? {
            let needle = Array("startxref".utf8)
            var i = bytes.count - needle.count
            let stop = max(0, bytes.count - 4096)
            while i >= stop {
                if bytes[i] == needle[0] && Array(bytes[i..<i + needle.count]) == needle {
                    var lx = PDFLexer(bytes: bytes, at: i + needle.count)
                    if case .int(let v)? = try? lx.object(depth: 0), v >= 0, v < bytes.count { return Int(v) }
                    return nil
                }
                i -= 1
            }
            return nil
        }

        struct Section { var trailer: PDFDictionary; var kind: SectionKind }

        /// Reads one section at `offset`, merging its entries under the ones already known (newer sections first).
        mutating func readSection(at offset: Int) -> Section? {
            var lx = PDFLexer(bytes: bytes, at: offset)
            lx.skipSpace()
            if lx.matchKeyword("xref") {
                // Classic table.
                var entries: [Int: XRefEntry] = [:]
                while true {
                    lx.skipSpace()
                    if lx.peekKeyword("trailer") { _ = lx.matchKeyword("trailer"); break }
                    guard case .int(let startNum)? = try? lx.number(), case .int(let count)? = try? lx.number(),
                          startNum >= 0, count >= 0, count <= PDFObjectIndex.maxXRefEntries,
                          startNum <= Int64(Int32.max) - count else { return nil }
                    for k in 0..<Int(count) {
                        guard case .int(let off)? = try? lx.number(), case .int(let gen)? = try? lx.number() else { return nil }
                        lx.skipSpace()
                        guard lx.pos < bytes.count else { return nil }
                        let t = bytes[lx.pos]
                        lx.pos += 1
                        let num = Int(startNum) + k
                        if t == UInt8(ascii: "n") {
                            entries[num] = .offset(Int(off), generation: Int(gen))
                        } else if t == UInt8(ascii: "f") {
                            entries[num] = .free
                        } else { return nil }
                    }
                    guard xref.count + entries.count <= PDFObjectIndex.maxXRefEntries else { return nil }
                }
                guard case .dict(let trailer)? = try? lx.object(depth: 0) else { return nil }
                var kind = SectionKind.table
                // Hybrid: the table's entries win, then the stream's (ISO 32000 7.5.8.4).
                for (k, v) in entries where xref[k] == nil { xref[k] = v }
                if let stm = trailer["XRefStm"]?.intValue {
                    kind = .hybrid
                    guard readXRefStream(at: stm) != nil else { fail("/XRefStm roto"); return Section(trailer: trailer, kind: kind) }
                }
                return Section(trailer: trailer, kind: kind)
            }
            guard let d = readXRefStream(at: offset) else { return nil }
            return Section(trailer: d, kind: .stream)
        }

        /// Reads a cross-reference stream object at `offset` (entries merged under the known ones); its dictionary.
        mutating func readXRefStream(at offset: Int) -> PDFDictionary? {
            var lx = PDFLexer(bytes: bytes, at: offset)
            guard let header = lx.objectHeader(),
                  let (dict, raw) = lx.streamObject(maxRaw: PDFObjectIndex.maxObjectStreamBytes, resolveLength: { _ in nil }),
                  dict["Type"]?.nameValue == "XRef" else { return nil }
            _ = header
            guard let data = decode(raw, dict: dict, limit: PDFObjectIndex.maxObjectStreamBytes) else { return nil }
            guard let w = dict["W"]?.arrayValue?.compactMap(\.intValue), w.count == 3, w.allSatisfy({ (0...8).contains($0) }) else { return nil }
            let rowSize = w.reduce(0, +)
            guard rowSize > 0 else { return nil }
            let sizeValue = dict["Size"]?.intValue ?? 0
            var index = dict["Index"]?.arrayValue?.compactMap(\.intValue) ?? [0, sizeValue]
            if index.count % 2 != 0 { index.removeLast() }
            var row = 0
            var entries: [Int: XRefEntry] = [:]
            func field(_ r: Int, _ f: Int) -> Int {
                var start = r * rowSize
                for k in 0..<f { start += w[k] }
                if w[f] == 0 { return f == 0 ? 1 : 0 }
                var v = 0
                for k in 0..<w[f] { v = (v << 8) | Int(data[start + k]) }
                return v
            }
            var i = 0
            while i + 1 < index.count {
                let first = index[i], count = index[i + 1]
                guard first >= 0, count >= 0, count <= PDFObjectIndex.maxXRefEntries, first <= Int(Int32.max) - count else { return nil }
                for k in 0..<count {
                    guard (row + 1) * rowSize <= data.count else { return nil }
                    let t = field(row, 0), a = field(row, 1), b = field(row, 2)
                    switch t {
                    case 0: entries[first + k] = .free
                    case 1: entries[first + k] = .offset(a, generation: b)
                    case 2: entries[first + k] = .compressed(stream: a, index: b)
                    default: break
                    }
                    row += 1
                }
                i += 2
            }
            guard xref.count + entries.count <= PDFObjectIndex.maxXRefEntries else { return nil }
            for (k, v) in entries where xref[k] == nil { xref[k] = v }
            return dict
        }

        /// Flate (zlib) with optional PNG predictors; other filters are refused.
        func decode(_ raw: [UInt8], dict: PDFDictionary, limit: Int) -> [UInt8]? {
            var filters: [String] = []
            if let f = dict["Filter"] {
                if let n = f.nameValue { filters = [n] } else if let a = f.arrayValue { filters = a.compactMap(\.nameValue) }
            }
            guard filters.count <= 1 else { return nil }
            var out = raw
            if filters.first == "FlateDecode" {
                guard let inflated = PDFObjectIndex.inflate(raw, limit: limit) else { return nil }
                out = inflated
            } else if let f = filters.first {
                _ = f
                return nil
            }
            var parms = dict["DecodeParms"]
            if let a = parms?.arrayValue { parms = a.first }
            if let p = parms?.dictValue, let predictor = p["Predictor"]?.intValue, predictor >= 10 {
                let columns = p["Columns"]?.intValue ?? 1
                guard columns > 0, columns <= 1 << 16 else { return nil }
                return PDFObjectIndex.unpredictPNG(out, columns: columns)
            }
            return out
        }

        // MARK: Objects

        /// The object `number` (generation from the xref). `verified` problems are recorded when its offset does
        /// not point at the expected header.
        mutating func resolve(_ number: Int, depth: Int = 0) -> PDFObject? {
            guard depth < PDFObjectIndex.maxDepth, !resolving.contains(number) else { fail("referencias circulares"); return nil }
            resolving.insert(number)
            defer { resolving.remove(number) }
            switch xref[number] {
            case .offset(let off, let gen)?:
                var lx = PDFLexer(bytes: bytes, at: off)
                guard let h = lx.objectHeader(), h.number == number, h.generation == gen else {
                    fail("el objeto \(number) no está donde dice la tabla"); return nil
                }
                guard let o = try? lx.object(depth: 0) else { fail("objeto \(number) ilegible"); return nil }
                return o
            case .compressed(let stm, let idx)?:
                guard let os = objectStream(stm) else { fail("flujo de objetos \(stm) ilegible"); return nil }
                guard let rel = os.offsets[number] else { fail("objeto \(number) falta en su flujo"); return nil }
                _ = idx
                var lx = PDFLexer(bytes: os.data, at: PDFLexer.sum(os.first, rel))
                guard let o = try? lx.object(depth: 0) else { fail("objeto \(number) ilegible"); return nil }
                return o
            default:
                return nil
            }
        }

        mutating func objectStream(_ number: Int) -> (first: Int, offsets: [Int: Int], data: [UInt8])? {
            if let c = objectStreams[number] { return c }
            guard case .offset(let off, let gen)? = xref[number] else { return nil }
            var lx = PDFLexer(bytes: bytes, at: off)
            guard let h = lx.objectHeader(), h.number == number, h.generation == gen else { return nil }
            var copy = self
            guard let (dict, raw) = lx.streamObject(maxRaw: PDFObjectIndex.maxObjectStreamBytes,
                                                    resolveLength: { n in copy.resolve(n)?.intValue }),
                  dict["Type"]?.nameValue == "ObjStm",
                  let n = dict["N"]?.intValue, let first = dict["First"]?.intValue, n >= 0, n <= 1_000_000, first >= 0,
                  let data = decode(raw, dict: dict, limit: PDFObjectIndex.maxObjectStreamBytes), first <= data.count else { return nil }
            problems = copy.problems
            var hx = PDFLexer(bytes: data)
            var offsets: [Int: Int] = [:]
            for _ in 0..<n {
                guard case .int(let num)? = try? hx.number(), case .int(let rel)? = try? hx.number() else { return nil }
                offsets[Int(num)] = Int(rel)
            }
            let entry = (first: first, offsets: offsets, data: data)
            objectStreams[number] = entry
            return entry
        }

        mutating func deref(_ o: PDFObject?, depth: Int = 0) -> PDFObject? {
            guard let o else { return nil }
            if case .ref(let n, _) = o { return resolve(n, depth: depth + 1) }
            return o
        }

        // MARK: Page tree

        struct Inherited { var mediaBox: [Double]?; var cropBox: [Double]?; var rotate: Int? }

        mutating func readPages(root: PDFObject?) -> [PageEntry] {
            guard let catalog = deref(root)?.dictValue, let pagesRef = catalog["Pages"] else { fail("sin /Root /Pages"); return [] }
            var out: [PageEntry] = []
            var visited = Set<Int>()
            func boxes(_ d: PDFDictionary, _ key: String, _ me: inout Self) -> [Double]? {
                guard let a = me.deref(d[key])?.arrayValue, a.count == 4 else { return nil }
                let v = a.compactMap { me.deref($0)?.doubleValue }
                return v.count == 4 ? v : nil
            }
            func walk(_ ref: PDFObject, inherited: Inherited, depth: Int, me: inout Self) {
                guard depth <= PDFObjectIndex.maxDepth, out.count < PDFObjectIndex.maxPages else { me.fail("árbol de páginas demasiado profundo"); return }
                guard case .ref(let num, let gen) = ref else { me.fail("página sin referencia indirecta"); return }
                guard visited.insert(num).inserted else { me.fail("árbol de páginas con ciclos"); return }
                guard let d = me.resolve(num)?.dictValue else { me.fail("nodo \(num) ilegible"); return }
                var inh = inherited
                if let b = boxes(d, "MediaBox", &me) { inh.mediaBox = b }
                if let b = boxes(d, "CropBox", &me) { inh.cropBox = b }
                if let r = me.deref(d["Rotate"])?.intValue { inh.rotate = r }
                let type = d["Type"]?.nameValue
                if type == "Pages" || (type == nil && d["Kids"] != nil) {
                    guard let kids = me.deref(d["Kids"])?.arrayValue else { me.fail("/Kids ilegible"); return }
                    for k in kids { walk(k, inherited: inh, depth: depth + 1, me: &me) }
                    return
                }
                var annots: [PDFObject] = []
                if let a = d["Annots"] {
                    if case .ref = a {
                        guard let arr = me.deref(a)?.arrayValue else { me.fail("/Annots ilegible"); return }
                        annots = arr
                    } else if let arr = a.arrayValue {
                        annots = arr
                    } else {
                        me.fail("/Annots no es un arreglo"); return
                    }
                }
                let media = inh.mediaBox ?? [0, 0, 612, 792]
                let crop = inh.cropBox.map { PDFObjectIndex.intersect($0, media) } ?? media
                let rot = (((inh.rotate ?? 0) % 360) + 360) % 360
                out.append(PageEntry(number: num, generation: gen, dictionary: d, annots: annots, mediaBox: PDFObjectIndex.normalized(media),
                                     cropBox: PDFObjectIndex.normalized(crop), rotate: rot - rot % 90))
            }
            var me = self
            walk(pagesRef, inherited: Inherited(), depth: 0, me: &me)
            self = me
            return out
        }
    }

    static func normalized(_ b: [Double]) -> [Double] { [min(b[0], b[2]), min(b[1], b[3]), max(b[0], b[2]), max(b[1], b[3])] }

    static func intersect(_ a: [Double], _ b: [Double]) -> [Double] {
        let x = normalized(a), y = normalized(b)
        let r = [max(x[0], y[0]), max(x[1], y[1]), min(x[2], y[2]), min(x[3], y[3])]
        return r[2] > r[0] && r[3] > r[1] ? r : y
    }

    /// zlib inflate bounded to `limit` output bytes; nil on any error or overflow.
    static func inflate(_ input: [UInt8], limit: Int) -> [UInt8]? {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var out = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var input = input
        let ok: Bool = input.withUnsafeMutableBufferPointer { inBuf in
            stream.next_in = inBuf.baseAddress
            stream.avail_in = uInt(inBuf.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk.count - Int(stream.avail_out)
                out.append(contentsOf: chunk[0..<produced])
                if out.count > limit { return false }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return status == Z_BUF_ERROR && stream.avail_in == 0 && produced == 0 ? true : false }
                if stream.avail_in == 0 && produced == 0 { return true }
            }
        }
        return ok ? out : nil
    }

    /// Undoes PNG predictors (one filter byte per row of `columns` bytes).
    static func unpredictPNG(_ data: [UInt8], columns: Int) -> [UInt8]? {
        let rowLen = columns + 1
        guard data.count % rowLen == 0 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count / rowLen * columns)
        var prev = [UInt8](repeating: 0, count: columns)
        for r in 0..<(data.count / rowLen) {
            let filter = data[r * rowLen]
            var cur = [UInt8](repeating: 0, count: columns)
            for c in 0..<columns {
                let x = data[r * rowLen + 1 + c]
                let a = c > 0 ? cur[c - 1] : 0, b = prev[c], cc = c > 0 ? prev[c - 1] : 0
                switch filter {
                case 0: cur[c] = x
                case 1: cur[c] = x &+ a
                case 2: cur[c] = x &+ b
                case 3: cur[c] = x &+ UInt8((Int(a) + Int(b)) / 2)
                case 4:
                    let p = Int(a) + Int(b) - Int(cc)
                    let pa = abs(p - Int(a)), pb = abs(p - Int(b)), pc = abs(p - Int(cc))
                    cur[c] = x &+ (pa <= pb && pa <= pc ? a : (pb <= pc ? b : cc))
                default: return nil
                }
            }
            out.replaceSubrange(r * columns..<(r + 1) * columns, with: cur)
            prev = cur
        }
        return out
    }
}

/// A small PDF tokenizer/parser over bytes (objects only; content streams are never parsed here).
struct PDFLexer {
    let bytes: [UInt8]
    var pos = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    /// A lexer at `offset`, or at the end when `offset` is outside the bytes (a negative or too large offset read
    /// from a hostile file then simply finds nothing).
    init(bytes: [UInt8], at offset: Int) {
        self.bytes = bytes
        pos = offset >= 0 && offset <= bytes.count ? offset : bytes.count
    }

    /// `a + b`, or -1 (outside any bytes) when it overflows.
    static func sum(_ a: Int, _ b: Int) -> Int {
        let (s, overflow) = a.addingReportingOverflow(b)
        return overflow ? -1 : s
    }

    /// The value of an ASCII hex digit.
    static func hexDigit(_ b: UInt8) -> UInt8? {
        switch b {
        case 48...57: return b - 48
        case 65...70: return b - 55
        case 97...102: return b - 87
        default: return nil
        }
    }

    struct ParseError: Error {}

    static func isSpace(_ b: UInt8) -> Bool { b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32 }
    static func isDelimiter(_ b: UInt8) -> Bool { "()<>[]{}/%".utf8.contains(b) }

    mutating func skipSpace() {
        while pos < bytes.count {
            let b = bytes[pos]
            if Self.isSpace(b) { pos += 1; continue }
            if b == UInt8(ascii: "%") {
                while pos < bytes.count && bytes[pos] != 10 && bytes[pos] != 13 { pos += 1 }
                continue
            }
            break
        }
    }

    func peekKeyword(_ k: String) -> Bool {
        let kb = Array(k.utf8)
        guard pos + kb.count <= bytes.count, Array(bytes[pos..<pos + kb.count]) == kb else { return false }
        let after = pos + kb.count
        return after == bytes.count || Self.isSpace(bytes[after]) || Self.isDelimiter(bytes[after])
    }

    mutating func matchKeyword(_ k: String) -> Bool {
        skipSpace()
        guard peekKeyword(k) else { return false }
        pos += k.utf8.count
        return true
    }

    mutating func regularToken() -> [UInt8] {
        let start = pos
        while pos < bytes.count && !Self.isSpace(bytes[pos]) && !Self.isDelimiter(bytes[pos]) { pos += 1 }
        return Array(bytes[start..<pos])
    }

    mutating func number() throws -> PDFObject {
        skipSpace()
        let tok = regularToken()
        guard let o = Self.numberValue(tok) else { throw ParseError() }
        return o
    }

    static func numberValue(_ tok: [UInt8]) -> PDFObject? {
        guard !tok.isEmpty, tok.count <= 40 else { return nil }
        var digits = 0, dots = 0
        for (i, b) in tok.enumerated() {
            if b >= 48 && b <= 57 { digits += 1 } else if b == UInt8(ascii: ".") { dots += 1 }
            else if (b == UInt8(ascii: "-") || b == UInt8(ascii: "+")) && i == 0 {} else { return nil }
        }
        guard digits > 0, dots <= 1 else { return nil }
        let s = String(decoding: tok, as: UTF8.self)
        if dots == 0, let v = Int64(s.hasPrefix("+") ? String(s.dropFirst()) : s) { return .int(v) }
        return .real(s)
    }

    /// `n g obj` at the current position.
    mutating func objectHeader() -> (number: Int, generation: Int)? {
        skipSpace()
        guard case .int(let n)? = try? number(), case .int(let g)? = try? number(), matchKeyword("obj"),
              n >= 0, g >= 0, n <= Int(Int32.max), g <= 65_535 else { return nil }
        return (Int(n), Int(g))
    }

    /// A stream object's dictionary and raw bytes (after `n g obj`). `/Length` may be indirect
    /// (`resolveLength`); otherwise, or when it does not end at `endstream`, the bytes up to `endstream` are used.
    /// Streams whose raw bytes exceed `maxRaw` are refused.
    mutating func streamObject(maxRaw: Int, resolveLength: (Int) -> Int?) -> (PDFDictionary, [UInt8])? {
        guard case .dict(let d)? = try? object(depth: 0) else { return nil }
        skipSpace()
        guard peekKeyword("stream") else { return nil }
        pos += 6
        if pos < bytes.count && bytes[pos] == 13 { pos += 1 }
        if pos < bytes.count && bytes[pos] == 10 { pos += 1 }
        let start = pos
        var length: Int?
        if let l = d["Length"]?.intValue { length = l } else if let r = d["Length"]?.refValue { length = resolveLength(r.number) }
        if let length, length >= 0, length <= bytes.count - start {
            var lx = PDFLexer(bytes: bytes, at: start + length)
            if lx.matchKeyword("endstream") {
                guard length <= maxRaw else { return nil }
                return (d, Array(bytes[start..<start + length]))
            }
        }
        guard let end = PDFObjectIndex.firstIndex(of: Array("endstream".utf8), in: bytes, from: start, limit: bytes.count) else { return nil }
        var e = end
        if e > start && bytes[e - 1] == 10 { e -= 1 }
        if e > start && bytes[e - 1] == 13 { e -= 1 }
        guard e - start <= maxRaw else { return nil }
        return (d, Array(bytes[start..<e]))
    }

    mutating func object(depth: Int) throws -> PDFObject {
        guard depth <= PDFObjectIndex.maxDepth else { throw ParseError() }
        skipSpace()
        guard pos < bytes.count else { throw ParseError() }
        let b = bytes[pos]
        switch b {
        case UInt8(ascii: "/"):
            pos += 1
            let tok = regularToken()
            var name = String.UnicodeScalarView()
            var i = 0
            while i < tok.count {
                if tok[i] == UInt8(ascii: "#"), i + 2 < tok.count,
                   let hi = Self.hexDigit(tok[i + 1]), let lo = Self.hexDigit(tok[i + 2]) {
                    name.append(Unicode.Scalar(hi << 4 | lo)); i += 3
                } else {
                    name.append(Unicode.Scalar(tok[i])); i += 1
                }
            }
            return .name(String(name))
        case UInt8(ascii: "("):
            return .string(Data(try literalString()), hex: false)
        case UInt8(ascii: "<"):
            if pos + 1 < bytes.count && bytes[pos + 1] == UInt8(ascii: "<") {
                pos += 2
                var d = PDFDictionary()
                while true {
                    skipSpace()
                    guard pos < bytes.count else { throw ParseError() }
                    if bytes[pos] == UInt8(ascii: ">") {
                        guard pos + 1 < bytes.count, bytes[pos + 1] == UInt8(ascii: ">") else { throw ParseError() }
                        pos += 2
                        return .dict(d)
                    }
                    guard case .name(let key) = try object(depth: depth + 1) else { throw ParseError() }
                    let value = try object(depth: depth + 1)
                    guard d.entries.count < 100_000 else { throw ParseError() }
                    if d[key] == nil { d.entries.append(.init(key, value)) }
                }
            }
            pos += 1
            var hex: [UInt8] = []
            while pos < bytes.count && bytes[pos] != UInt8(ascii: ">") {
                let c = bytes[pos]
                pos += 1
                if Self.isSpace(c) { continue }
                guard let v = Self.hexDigit(c) else { throw ParseError() }
                hex.append(v)
            }
            guard pos < bytes.count else { throw ParseError() }
            pos += 1
            if hex.count % 2 == 1 { hex.append(0) }
            var out = [UInt8]()
            var i = 0
            while i < hex.count { out.append(hex[i] << 4 | hex[i + 1]); i += 2 }
            return .string(Data(out), hex: true)
        case UInt8(ascii: "["):
            pos += 1
            var a: [PDFObject] = []
            while true {
                skipSpace()
                guard pos < bytes.count else { throw ParseError() }
                if bytes[pos] == UInt8(ascii: "]") { pos += 1; return .array(a) }
                guard a.count < 1_000_000 else { throw ParseError() }
                a.append(try object(depth: depth + 1))
            }
        default:
            let save = pos
            let tok = regularToken()
            guard !tok.isEmpty else { throw ParseError() }
            switch String(decoding: tok, as: UTF8.self) {
            case "null": return .null
            case "true": return .bool(true)
            case "false": return .bool(false)
            default: break
            }
            guard let n = Self.numberValue(tok) else { pos = save; throw ParseError() }
            // `n g R`?
            if case .int(let num) = n, num >= 0 {
                let mark = pos
                skipSpace()
                let t2 = regularToken()
                if case .int(let gen)? = Self.numberValue(t2), gen >= 0 {
                    skipSpace()
                    if pos < bytes.count && bytes[pos] == UInt8(ascii: "R"),
                       pos + 1 == bytes.count || Self.isSpace(bytes[pos + 1]) || Self.isDelimiter(bytes[pos + 1]) {
                        pos += 1
                        return .ref(Int(num), Int(gen))
                    }
                }
                pos = mark
            }
            return n
        }
    }

    mutating func literalString() throws -> [UInt8] {
        pos += 1
        var out: [UInt8] = []
        var depth = 1
        while pos < bytes.count {
            let c = bytes[pos]
            pos += 1
            switch c {
            case UInt8(ascii: "\\"):
                guard pos < bytes.count else { throw ParseError() }
                let e = bytes[pos]
                pos += 1
                switch e {
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case 13: if pos < bytes.count && bytes[pos] == 10 { pos += 1 }
                case 10: break
                case 48...55:
                    var v = Int(e - 48)
                    for _ in 0..<2 where pos < bytes.count && (48...55).contains(bytes[pos]) {
                        v = v * 8 + Int(bytes[pos] - 48); pos += 1
                    }
                    out.append(UInt8(v & 0xFF))
                default: out.append(e)
                }
            case UInt8(ascii: "("): depth += 1; out.append(c)
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return out }
                out.append(c)
            default: out.append(c)
            }
            guard out.count <= 64 << 20 else { throw ParseError() }
        }
        throw ParseError()
    }
}
