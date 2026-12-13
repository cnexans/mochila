import Foundation
import LibretaCore

/// A parsed XML node. Comments and processing instructions are dropped; CDATA sections become text (they count in
/// `textContent`, D26).
public indirect enum XMLNode: Hashable, Sendable {
    case element(XMLElement)
    case text(String)
}

/// One element: qualified name as written, resolved namespace, attributes in source order.
public struct XMLElement: Hashable, Sendable {
    public struct Attribute: Hashable, Sendable {
        /// As written («xlink:href»).
        public var name: String
        public var localName: String
        /// Resolved namespace URI (nil without prefix: attributes without prefix have no namespace).
        public var namespace: String?
        public var value: String
    }

    public var name: String
    public var localName: String
    public var namespace: String?
    public var attributes: [Attribute]
    public var children: [XMLNode]

    /// The value of the first attribute named `name` (as written) or whose local name is `name` and has no prefix.
    public func attribute(_ name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }

    /// The value of the attribute with this local name in `namespace` (nil namespace = unprefixed).
    public func attribute(local: String, namespace: String?) -> String? {
        attributes.first { $0.localName == local && $0.namespace == namespace }?.value
    }

    public var elements: [XMLElement] {
        children.compactMap { if case .element(let e) = $0 { return e } else { return nil } }
    }

    public func elements(local: String, namespace: String? = nil) -> [XMLElement] {
        elements.filter { $0.localName == local && (namespace == nil || $0.namespace == namespace) }
    }

    public func first(local: String, namespace: String? = nil) -> XMLElement? {
        elements.first { $0.localName == local && (namespace == nil || $0.namespace == namespace) }
    }

    /// Every descendant element in document order (depth-first, iterative).
    public func descendants() -> [XMLElement] {
        var out: [XMLElement] = []
        var stack: [XMLElement] = elements.reversed()
        while let e = stack.popLast() {
            out.append(e)
            stack.append(contentsOf: e.elements.reversed())
        }
        return out
    }

    /// Concatenated text of every descendant text node, in document order (DOM `textContent`).
    public var textContent: String {
        var out = ""
        var stack: [XMLNode] = children.reversed()
        while let n = stack.popLast() {
            switch n {
            case .text(let t): out += t
            case .element(let e): stack.append(contentsOf: e.children.reversed())
            }
        }
        return out
    }
}

/// A bounded, linear-time XML parser (docs/SPEC.md «Security» XML): no DTD processing (a `<!DOCTYPE>` is skipped, one
/// with an internal subset is refused), only the five XML entities, numeric references and the HTML5 named entity
/// table, no external entities; depth ≤ 256, ≤ 256 attributes per element, ≤ 16 MiB per document, ≤ 2 000 000 nodes.
/// UTF-8 (a UTF-8 BOM is skipped) and UTF-16 with a BOM; an XML declaration naming ISO-8859-1 / windows-1252 is
/// honoured. Errors are `invalid` with a Spanish message.
public enum XMLReader {
    public static let maxBytes = 16 << 20
    public static let maxDepth = 256
    public static let maxAttributes = 256
    public static let maxNodes = 2_000_000

    static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    public static func parse(_ data: Data, what: String = "XML") throws -> XMLElement {
        guard data.count <= maxBytes else { throw LibretaError(.invalid, "\(what): el documento supera 16 MiB") }
        let bytes = try utf8Bytes(data, what: what)
        var p = Parser(bytes: bytes, what: what)
        return try p.document()
    }

    public static func parse(_ text: String, what: String = "XML") throws -> XMLElement {
        try parse(Data(text.utf8), what: what)
    }

    static func utf8Bytes(_ data: Data, what: String) throws -> [UInt8] {
        let b = [UInt8](data)
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { return Array(b[3...]) }
        if b.count >= 2, (b[0] == 0xFE && b[1] == 0xFF) || (b[0] == 0xFF && b[1] == 0xFE) {
            let enc: String.Encoding = b[0] == 0xFE ? .utf16BigEndian : .utf16LittleEndian
            guard let s = String(data: Data(b[2...]), encoding: enc) else { throw LibretaError(.invalid, "\(what): texto UTF-16 no válido") }
            return Array(s.utf8)
        }
        // <?xml … encoding="ISO-8859-1"?>
        if b.count > 5, b[0] == 0x3C, b[1] == 0x3F {
            let end = b.prefix(200).firstIndex(of: 0x3E) ?? min(b.count, 200)
            let decl = String(decoding: b[0..<end], as: UTF8.self).lowercased()
            if decl.contains("iso-8859-1") || decl.contains("latin1") || decl.contains("windows-1252") || decl.contains("cp1252") {
                return Array(String(decoding: b.map { UInt16($0) }, as: UTF16.self).utf8)
            }
        }
        return b
    }

    /// Named entities: the five XML ones and the HTML5 table (without the «;»).
    static let entities: [String: String] = {
        var d: [String: String] = [:]
        for row in HTMLEntitiesData.packed.split(separator: ";") {
            guard let eq = row.firstIndex(of: "=") else { continue }
            let name = String(row[..<eq])
            var value = String.UnicodeScalarView()
            for hex in row[row.index(after: eq)...].split(separator: ",") {
                if let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) { value.append(u) }
            }
            d[name] = String(value)
        }
        for (k, v) in ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"] { d[k] = v }
        return d
    }()

    struct Parser {
        let bytes: [UInt8]
        let what: String
        var i = 0
        var nodes = 0

        init(bytes: [UInt8], what: String) { self.bytes = bytes; self.what = what }

        func fail(_ message: String) -> LibretaError {
            LibretaError(.invalid, "\(what) no válido: \(message) (byte \(i))")
        }

        func peek(_ s: String) -> Bool {
            let u = Array(s.utf8)
            guard i + u.count <= bytes.count else { return false }
            for k in 0..<u.count where bytes[i + k] != u[k] { return false }
            return true
        }

        static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }

        mutating func skipSpace() { while i < bytes.count, Self.isSpace(bytes[i]) { i += 1 } }

        /// Skips past `terminator`; fails when it is missing.
        mutating func skip(past terminator: String, what thing: String) throws {
            let t = Array(terminator.utf8)
            while i + t.count <= bytes.count {
                if bytes[i] == t[0] {
                    var ok = true
                    for k in 1..<t.count where bytes[i + k] != t[k] { ok = false; break }
                    if ok { i += t.count; return }
                }
                i += 1
            }
            throw fail("\(thing) sin cerrar")
        }

        /// Prolog and misc: XML declaration, comments, PIs, one DOCTYPE without internal subset.
        mutating func misc(allowDoctype: Bool) throws {
            while true {
                skipSpace()
                if peek("<?") { try skip(past: "?>", what: "instrucción de procesamiento"); continue }
                if peek("<!--") { try skip(past: "-->", what: "comentario"); continue }
                if peek("<!DOCTYPE") || peek("<!doctype") {
                    guard allowDoctype else { throw fail("DOCTYPE fuera de lugar") }
                    // Skip it; an internal subset («[») is refused (no DTD processing).
                    var quote: UInt8?
                    while i < bytes.count {
                        let b = bytes[i]
                        if let q = quote { if b == q { quote = nil } }
                        else if b == 0x22 || b == 0x27 { quote = b }
                        else if b == 0x5B { throw LibretaError(.invalid, "\(what) no válido: DTD interna no permitida") }
                        else if b == 0x3E { i += 1; break }
                        i += 1
                    }
                    continue
                }
                return
            }
        }

        mutating func document() throws -> XMLElement {
            try misc(allowDoctype: true)
            guard i < bytes.count, bytes[i] == 0x3C else { throw fail("falta el elemento raíz") }
            let root = try element(depth: 1, scopes: [["xml": xmlNamespace]])
            try misc(allowDoctype: false)
            guard i >= bytes.count else { throw fail("contenido después del elemento raíz") }
            return root
        }

        mutating func name() throws -> String {
            let start = i
            while i < bytes.count {
                let b = bytes[i]
                if Self.isSpace(b) || b == 0x2F || b == 0x3E || b == 0x3D || b == 0x3C || b == 0x22 || b == 0x27 { break }
                i += 1
            }
            guard i > start else { throw fail("falta un nombre") }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }

        mutating func element(depth: Int, scopes: [[String: String]]) throws -> XMLElement {
            guard depth <= XMLReader.maxDepth else { throw LibretaError(.invalid, "\(what) no válido: más de \(XMLReader.maxDepth) niveles") }
            nodes += 1
            guard nodes <= XMLReader.maxNodes else { throw LibretaError(.invalid, "\(what) no válido: demasiados nodos") }
            i += 1 // <
            let qname = try name()
            var raw: [(String, String)] = []
            var selfClosing = false
            while true {
                skipSpace()
                guard i < bytes.count else { throw fail("etiqueta <\(qname)> sin cerrar") }
                if bytes[i] == 0x3E { i += 1; break }
                if bytes[i] == 0x2F {
                    guard i + 1 < bytes.count, bytes[i + 1] == 0x3E else { throw fail("«/» inesperado") }
                    i += 2; selfClosing = true; break
                }
                let an = try name()
                skipSpace()
                guard i < bytes.count, bytes[i] == 0x3D else { throw fail("atributo «\(an)» sin valor") }
                i += 1
                skipSpace()
                guard i < bytes.count, bytes[i] == 0x22 || bytes[i] == 0x27 else { throw fail("valor de «\(an)» sin comillas") }
                let q = bytes[i]
                i += 1
                let start = i
                while i < bytes.count, bytes[i] != q {
                    if bytes[i] == 0x3C { throw fail("«<» en el valor de «\(an)»") }
                    i += 1
                }
                guard i < bytes.count else { throw fail("valor de «\(an)» sin cerrar") }
                let value = try decode(bytes[start..<i], attribute: true)
                i += 1
                if raw.contains(where: { $0.0 == an }) { throw fail("atributo «\(an)» repetido") }
                raw.append((an, value))
                guard raw.count <= XMLReader.maxAttributes else {
                    throw LibretaError(.invalid, "\(what) no válido: más de \(XMLReader.maxAttributes) atributos en <\(qname)>")
                }
            }
            var scope = scopes.last ?? [:]
            var declared = false
            for (n, v) in raw {
                if n == "xmlns" { scope[""] = v; declared = true }
                else if n.hasPrefix("xmlns:") { scope[String(n.dropFirst(6))] = v; declared = true }
            }
            let newScopes = declared ? scopes + [scope] : scopes
            func split(_ q: String) -> (String?, String) {
                if let c = q.firstIndex(of: ":") { return (String(q[..<c]), String(q[q.index(after: c)...])) }
                return (nil, q)
            }
            let (prefix, local) = split(qname)
            let ns = prefix.map { scope[$0] } ?? scope[""]
            var attributes: [XMLElement.Attribute] = []
            for (n, v) in raw where n != "xmlns" && !n.hasPrefix("xmlns:") {
                let (ap, al) = split(n)
                attributes.append(XMLElement.Attribute(name: n, localName: al, namespace: ap.flatMap { scope[$0] }, value: v))
            }
            var el = XMLElement(name: qname, localName: local, namespace: ns ?? nil, attributes: attributes, children: [])
            if selfClosing { return el }
            var text: [UInt8] = []
            func flush(_ el: inout XMLElement, _ p: inout Parser) throws {
                guard !text.isEmpty else { return }
                p.nodes += 1
                guard p.nodes <= XMLReader.maxNodes else { throw LibretaError(.invalid, "\(p.what) no válido: demasiados nodos") }
                el.children.append(.text(try p.decode(text[...], attribute: false)))
                text.removeAll(keepingCapacity: true)
            }
            while true {
                guard i < bytes.count else { throw fail("<\(qname)> sin cerrar") }
                let b = bytes[i]
                if b == 0x3C {
                    if peek("</") {
                        try flush(&el, &self)
                        i += 2
                        let end = try name()
                        skipSpace()
                        guard i < bytes.count, bytes[i] == 0x3E else { throw fail("cierre </\(end)> mal formado") }
                        i += 1
                        guard end == qname else { throw fail("se esperaba </\(qname)> y vino </\(end)>") }
                        return el
                    }
                    if peek("<!--") { try skip(past: "-->", what: "comentario"); continue }
                    if peek("<![CDATA[") {
                        i += 9
                        let start = i
                        try skip(past: "]]>", what: "CDATA")
                        try flush(&el, &self)
                        nodes += 1
                        el.children.append(.text(String(decoding: bytes[start..<(i - 3)], as: UTF8.self)))
                        continue
                    }
                    if peek("<?") { try skip(past: "?>", what: "instrucción de procesamiento"); continue }
                    if peek("<!") { throw fail("declaración no permitida") }
                    try flush(&el, &self)
                    let child = try element(depth: depth + 1, scopes: newScopes)
                    el.children.append(.element(child))
                    continue
                }
                text.append(b)
                i += 1
            }
        }

        /// Text with references decoded; attribute values normalize tabs and line breaks to spaces.
        func decode(_ slice: ArraySlice<UInt8>, attribute: Bool) throws -> String {
            guard slice.contains(0x26) || (attribute && slice.contains(where: { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })) || slice.contains(0x0D) else {
                return String(decoding: slice, as: UTF8.self)
            }
            var out: [UInt8] = []
            out.reserveCapacity(slice.count)
            var k = slice.startIndex
            while k < slice.endIndex {
                let b = slice[k]
                if b == 0x26 {
                    guard let semi = slice[k..<min(slice.endIndex, k + 40)].firstIndex(of: 0x3B) else { throw fail("«&» sin «;»") }
                    let ref = String(decoding: slice[(k + 1)..<semi], as: UTF8.self)
                    if ref.hasPrefix("#") {
                        let hex = ref.hasPrefix("#x") || ref.hasPrefix("#X")
                        guard let v = UInt32(ref.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), v != 0,
                              let u = Unicode.Scalar(v) else { throw fail("referencia «&\(ref);» no válida") }
                        out.append(contentsOf: Array(String(Character(u)).utf8))
                    } else {
                        guard let v = XMLReader.entities[ref] else { throw fail("entidad «&\(ref);» desconocida") }
                        out.append(contentsOf: Array(v.utf8))
                    }
                    k = semi + 1
                    continue
                }
                if b == 0x0D {
                    // CR LF and lone CR → LF (attribute: space).
                    out.append(attribute ? 0x20 : 0x0A)
                    if k + 1 < slice.endIndex, slice[k + 1] == 0x0A { k += 1 }
                } else if attribute && (b == 0x09 || b == 0x0A) {
                    out.append(0x20)
                } else {
                    out.append(b)
                }
                k += 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
