import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Conformance of A10 (docs/SPEC.md «Core additions for Lecturas»): `pdf.objindex` (`PDFObjectIndex.read`; the
/// trailer, page dictionaries and annotations as `PDFObjectWriter` text), `pdf.objwriter` (an object parsed by the
/// index's lexer and written back), `pdf.objnumber` and `pdf.objindirect`, over `conformance/pdf/objindex.json` and
/// `pdf/files/objindex-*.pdf` (written by `pdf/make-objindex-pdfs.py`). The Kotlin runner reads the files through
/// `PdfSource.file` (A9).
enum ObjectIndexConformance {
    static func json(_ i: PDFObjectIndex) -> JSONValue {
        .object([
            "trailer": .string(PDFObjectWriter.string(.dict(i.trailer))),
            "size": .int(i.size),
            "startxref": .int(i.startxref),
            "lastSection": .string(i.lastSection.rawValue),
            "verified": .bool(i.verified),
            "problems": .array(i.problems.map(JSONValue.string)),
            "hasEncryption": .bool(i.hasEncryption),
            "pages": .array(i.pages.map { p in
                .object([
                    "number": .int(p.number), "generation": .int(p.generation),
                    "dictionary": .string(PDFObjectWriter.string(.dict(p.dictionary))),
                    "annots": .string(PDFObjectWriter.string(.array(p.annots))),
                    "mediaBox": .array(p.mediaBox.map(JSONValue.number)), "cropBox": .array(p.cropBox.map(JSONValue.number)),
                    "rotate": .int(p.rotate),
                ])
            }),
        ])
    }

    static func parse(_ text: String) throws -> PDFObject {
        var lx = PDFLexer(bytes: Array(text.utf8))
        guard let o = try? lx.object(depth: 0) else { throw LibretaError(.invalid, "Objeto PDF ilegible") }
        return o
    }

    static func run(_ fn: String, _ input: JSONValue, root: URL) throws -> JSONValue? {
        switch fn {
        case "pdf.objindex":
            let url = root.appendingPathComponent(input["file"]?.stringValue ?? "")
            return json(try PDFObjectIndex.read(data: try Data(contentsOf: url)))
        case "pdf.objwriter":
            return .string(PDFObjectWriter.string(try parse(input["pdf"]?.stringValue ?? "")))
        case "pdf.objnumber":
            return .string(PDFObjectWriter.number(input["n"]?.doubleValue ?? 0))
        case "pdf.objindirect":
            let o = try parse(input["pdf"]?.stringValue ?? "")
            let data = PDFObjectWriter.indirectObject(number: input["number"]?.intValue ?? 0, generation: input["generation"]?.intValue ?? 0,
                                                      o, stream: input["stream"]?.stringValue.map { Data($0.utf8) })
            return .string(String(decoding: data, as: UTF8.self))
        default:
            return nil
        }
    }
}
