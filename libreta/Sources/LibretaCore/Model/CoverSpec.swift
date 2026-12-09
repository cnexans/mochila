import Foundation

/// Cover designs (docs/SPEC.md "Covers"): 16 vector designs + `photo` (own image) + `none`.
/// Their drawing (display lists, palettes, variants) lives in `CoverRenderer` (Covers/).
public enum CoverDesign: String, CaseIterable, Sendable {
    case classicGreen = "classic-green"
    case classicBlue = "classic-blue"
    case classicRed = "classic-red"
    case classicMustard = "classic-mustard"
    case classicGray = "classic-gray"
    case classicPink = "classic-pink"
    case linen, kraft, leather, geometric, waves, dots, stripes, terrazzo, gingham, gradient
    case photo
    case none

    /// The 16 vector designs in picker order (mockup NewNotebook).
    public static let vectorDesigns: [CoverDesign] = [
        .classicGreen, .classicBlue, .classicRed, .classicMustard, .classicGray, .classicPink,
        .linen, .kraft, .leather, .geometric, .waves, .dots, .stripes, .terrazzo, .gingham, .gradient,
    ]

    public var isClassic: Bool { rawValue.hasPrefix("classic-") }

    /// Spanish label (mockup vocabulary).
    public var displayName: String {
        switch self {
        case .classicGreen, .classicBlue, .classicRed, .classicMustard, .classicGray, .classicPink: return "Clásica"
        case .linen: return "Lino"
        case .kraft: return "Kraft"
        case .leather: return "Cuero"
        case .geometric: return "Geométrico"
        case .waves: return "Ondas"
        case .dots: return "Lunares"
        case .stripes: return "Rayas"
        case .terrazzo: return "Terrazo"
        case .gingham: return "Cuadrillé"
        case .gradient: return "Degradado"
        case .photo: return "Foto"
        case .none: return "Sin portada"
        }
    }

    /// Base color of the classic hardcovers (docs/SPEC.md), nil for other designs.
    public var classicColor: String? {
        switch self {
        case .classicGreen: return "#2F4A3A"
        case .classicBlue: return "#23395B"
        case .classicRed: return "#8E2C2C"
        case .classicMustard: return "#C99A2E"
        case .classicGray: return "#4A4A4F"
        case .classicPink: return "#D99AA5"
        default: return nil
        }
    }
}

/// `cover_json`: `{design, color, showTitle, imageAssetId?}`. `color` is the selected variant as `#RRGGBB`
/// (for classic designs, their base color).
public struct CoverSpec: Hashable, Sendable {
    public var design: CoverDesign
    public var color: String
    public var showTitle: Bool
    /// sha256 of the cover photo (`photo` design only).
    public var imageAssetId: String?

    public init(design: CoverDesign, color: String? = nil, showTitle: Bool = true, imageAssetId: String? = nil) {
        self.design = design
        self.color = color ?? design.classicColor ?? "#2F4A3A"
        self.showTitle = showTitle
        self.imageAssetId = imageAssetId
    }

    /// Default of the new-notebook sheet: classic green with the title shown.
    public static let `default` = CoverSpec(design: .classicGreen)

    public var json: JSONValue {
        var o: [String: JSONValue] = ["design": .string(design.rawValue), "color": .string(color), "showTitle": .bool(showTitle)]
        if let imageAssetId { o["imageAssetId"] = .string(imageAssetId) }
        return .object(o)
    }

    public init(json: JSONValue?) throws {
        let r = try JSONReader(json, "portada")
        design = try r.enumValue("design", CoverDesign.self)
        let c = try r.string("color")
        guard let rgba = RGBAColor(hex: c) else { throw r.fail("color", "no es un color #RRGGBB: \(c)") }
        color = rgba.hexRGB
        showTitle = try r.bool("showTitle", default: true)
        imageAssetId = try r.optionalString("imageAssetId")
        if let a = imageAssetId, !IDGenerator.isAssetID(a) { throw r.fail("imageAssetId", "no es un sha256") }
        if design == .photo && imageAssetId == nil { throw r.fail("imageAssetId", "es obligatorio con la portada foto") }
        if design != .photo { imageAssetId = nil }
    }

    func validate() throws {
        _ = try CoverSpec(json: json)
    }
}

/// `background_json`: `null | {kind:"pdf", assetId, pageIndex} | {kind:"image", assetId}`.
public enum PageBackground: Hashable, Sendable {
    case none
    /// Page `pageIndex` (0-based) of a PDF asset.
    case pdf(assetId: String, pageIndex: Int)
    /// An image asset stretched to the page.
    case image(assetId: String)

    public var assetId: String? {
        switch self {
        case .none: return nil
        case .pdf(let a, _), .image(let a): return a
        }
    }

    /// nil for `.none` (stored as SQL NULL / JSON null).
    public var json: JSONValue {
        switch self {
        case .none: return .null
        case .pdf(let a, let i): return .object(["kind": .string("pdf"), "assetId": .string(a), "pageIndex": .int(i)])
        case .image(let a): return .object(["kind": .string("image"), "assetId": .string(a)])
        }
    }

    public init(json: JSONValue?) throws {
        guard let json, !json.isNull else { self = .none; return }
        let r = try JSONReader(json, "fondo")
        let asset = try r.string("assetId")
        guard IDGenerator.isAssetID(asset) else { throw r.fail("assetId", "no es un sha256") }
        switch try r.string("kind") {
        case "pdf":
            let i = try r.int("pageIndex")
            guard (0..<100_000).contains(i) else { throw r.fail("pageIndex", "fuera de rango") }
            self = .pdf(assetId: asset, pageIndex: i)
        case "image": self = .image(assetId: asset)
        case let k: throw r.fail("kind", "no válido: \(k)")
        }
    }
}
