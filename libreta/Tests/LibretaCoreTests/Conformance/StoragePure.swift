import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Pure functions of the storage half of the core (conformance/README.md "Pure functions").
enum StoragePure {
    static func run(_ fn: String, _ input: JSONValue, root: URL) throws -> JSONValue? {
        switch fn {
        case "json.canonical":
            return .string(CanonicalJSON.string(try JSONValue.parse(str(input, "text"))))
        case "json.number":
            guard let n = try JSONValue.parse(str(input, "text")).doubleValue else { throw LibretaError(.invalid, "not a number") }
            return .string(CanonicalJSON.number(n))
        case "sortkey.between":
            return .string(try SortKey.between(input["a"]?.stringValue, input["b"]?.stringValue))
        case "sortkey.betweenN":
            return .array(try SortKey.between(input["a"]?.stringValue, input["b"]?.stringValue, count: input["n"]?.intValue ?? 0)
                .map(JSONValue.string))
        case "sortkey.valid":
            return .bool(SortKey.isValid(try str(input, "key")))
        case "id.isValid":
            return .bool(IDGenerator.isID(try str(input, "id")))
        case "stroke.encode":
            let blob = try StrokeBlob.encode(try points(input["points"]))
            return .object(["base64": .string(blob.base64EncodedString()), "size": .int(blob.count)])
        case "stroke.decode":
            guard let d = Data(base64Encoded: try str(input, "base64")) else { throw LibretaError(.invalid, "base64") }
            let (pts, absent) = try StrokeBlob.decode(d)
            return .object(["pressureAbsent": .bool(absent), "points": .array(pts.map(pointJSON))])
        case "stroke.quantize":
            return .array(try StrokeBlob.quantized(try points(input["points"])).map(pointJSON))
        case "stroke.bounds":
            let content = try ElementContent.stroke(try StrokeStyle(json: input["style"]), points: try points(input["points"]))
            return try content.bounds().json
        case "element.validate":
            let kind = ElementKind(rawValue: try str(input, "kind"))
            guard let kind else { throw LibretaError(.invalid, "kind") }
            let blob = try input["stroke"]?.stringValue.map { s -> Data in
                guard let d = Data(base64Encoded: s) else { throw LibretaError(.invalid, "base64") }
                return d
            }
            let c = try ElementContent(kind: kind, data: input["data"], strokeBlob: blob)
            return .object(["data": c.dataJSON, "bounds": try c.bounds().json])
        case "markdown.plain":
            return .string(MarkdownPlain.plainText(try str(input, "text")))
        case "title.sanitize":
            return Titles.sanitize(try str(input, "text")).map(JSONValue.string) ?? .null
        case "title.collationKey":
            return .string(Titles.collationKey(try str(input, "text")))
        case "title.sortByName":
            let items = (input["titles"]?.arrayValue ?? []).enumerated().map { (i, t) in (title: t.stringValue ?? "", createdAt: Int64(0), id: String(format: "id%02d", i)) }
            return .array(items.sorted(by: Titles.nameOrder).map { .string($0.title) })
        case "paper.normalize":
            return try PaperSpec(json: input).json
        case "paper.change":
            let page = Page(id: "p", notebookId: "n", sortKey: "a0", paper: try PaperSpec(json: input["paper"]),
                            background: try PageBackground(json: input["background"]), createdAt: 0, updatedAt: 0)
            let c = input["change"]
            func e<E: RawRepresentable>(_ k: String, _ t: E.Type) -> E? where E.RawValue == String {
                c?[k]?.stringValue.flatMap(E.init(rawValue:))
            }
            let change = PaperChange(template: e("template", PaperTemplate.self), color: e("color", PaperColor.self),
                                     size: e("size", PaperSize.self), orientation: e("orientation", PaperOrientation.self),
                                     margin: c?["margin"]?.boolValue)
            return change.applied(to: page).json
        case "cover.normalize":
            return try CoverSpec(json: input).json
        case "background.normalize":
            return try PageBackground(json: input).json
        case "color.parse":
            return RGBAColor(hex: try str(input, "hex")).map { .string($0.hex) } ?? .null
        case "search.ftsQuery":
            return LibretaStore.ftsQuery(try str(input, "text")).map(JSONValue.string) ?? .null
        case "base64.isCanonical":
            return .bool(Base64Text.isCanonical(try str(input, "text")))
        default:
            return nil
        }
    }

    static func str(_ v: JSONValue, _ key: String) throws -> String {
        guard let s = v[key]?.stringValue else { throw LibretaError(.invalid, "conformance: missing \(key)") }
        return s
    }

    /// Points as `[x, y, pressure|null, tilt, azimuth, time]` arrays or objects.
    static func points(_ v: JSONValue?) throws -> [StrokePoint] {
        try (v?.arrayValue ?? []).map { p in
            if let a = p.arrayValue {
                func d(_ i: Int) -> Double? { i < a.count ? a[i].doubleValue : nil }
                guard let x = d(0), let y = d(1) else { throw LibretaError(.invalid, "conformance: bad point") }
                return StrokePoint(x: x, y: y, pressure: d(2), tilt: d(3) ?? 0, azimuth: d(4) ?? 0, time: d(5) ?? 0)
            }
            guard let x = p["x"]?.doubleValue, let y = p["y"]?.doubleValue else { throw LibretaError(.invalid, "conformance: bad point") }
            return StrokePoint(x: x, y: y, pressure: p["pressure"]?.doubleValue, tilt: p["tilt"]?.doubleValue ?? 0,
                               azimuth: p["azimuth"]?.doubleValue ?? 0, time: p["time"]?.doubleValue ?? 0)
        }
    }

    static func pointJSON(_ p: StrokePoint) -> JSONValue {
        .array([.number(p.x), .number(p.y), p.pressure.map(JSONValue.number) ?? .null, .number(p.tilt), .number(p.azimuth), .number(p.time)])
    }
}
