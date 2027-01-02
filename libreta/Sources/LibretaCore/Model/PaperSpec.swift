import Foundation

/// The 16 paper templates (docs/SPEC.md "Paper"). Geometry: `PaperGeometry` (Paper/). New ones go at the end: the order
/// is the one of the conformance hashes; pickers use `PaperGroup`.
public enum PaperTemplate: String, CaseIterable, Sendable {
    case blank
    case ruledNarrow = "ruled-narrow"
    case ruledMedium = "ruled-medium"
    case ruledWide = "ruled-wide"
    case grid5 = "grid-5"
    case grid10 = "grid-10"
    case dots
    case cornell
    case staff
    case isometric
    case flashcards
    case columns2 = "columns-2"
    case columns3 = "columns-3"
    case legalPad = "legal-pad"
    case calligraphy
    case guitarTab = "guitar-tab"

    /// The templates every version of Libreta knows.
    public static let firstGeneration: [PaperTemplate] = [.blank, .ruledNarrow, .ruledMedium, .ruledWide, .grid5, .grid10, .dots,
                                                          .cornell, .staff, .isometric]

    /// True for the templates added with the template bank (2027-01). Earlier versions cannot read them, so files and
    /// synced records that use one are marked as newer (`LibretaVersion.exchange(for:)`, `SyncStructure.syncTypeID(paper:)`)
    /// and those versions ask for an update.
    public var isSecondGeneration: Bool { !Self.firstGeneration.contains(self) }

    /// Spanish name shown in pickers (mockup vocabulary).
    public var displayName: String {
        switch self {
        case .blank: return "Lisa"
        case .ruledNarrow: return "Angosta"
        case .ruledMedium: return "Media"
        case .ruledWide: return "Ancha"
        case .grid5: return "Cuadros 5"
        case .grid10: return "Cuadros 10"
        case .dots: return "Punteada"
        case .cornell: return "Cornell"
        case .staff: return "Pentagrama"
        case .isometric: return "Isométrica"
        case .flashcards: return "Fichas"
        case .columns2: return "2 columnas"
        case .columns3: return "3 columnas"
        case .legalPad: return "Bloc legal"
        case .calligraphy: return "Caligrafía"
        case .guitarTab: return "Tablatura"
        }
    }
}

/// The sections of the template pickers, in order. Every template is in exactly one.
public enum PaperGroup: String, CaseIterable, Sendable {
    case essentials, writing, music

    public var displayName: String {
        switch self {
        case .essentials: return "Esenciales"
        case .writing: return "Escritura"
        case .music: return "Música"
        }
    }

    public var templates: [PaperTemplate] {
        switch self {
        case .essentials: return [.blank, .ruledNarrow, .ruledMedium, .ruledWide, .grid5, .grid10, .dots, .isometric, .flashcards]
        case .writing: return [.cornell, .columns2, .columns3, .legalPad, .calligraphy]
        case .music: return [.staff, .guitarTab]
        }
    }
}

/// The 4 paper colors. Their hex values (paper, lines, margin, default ink) live in `PaperPalette` (Paper/).
public enum PaperColor: String, CaseIterable, Sendable {
    case white, organic, yellow, black

    public var displayName: String {
        switch self {
        case .white: return "Blanca"
        case .organic: return "Orgánica"
        case .yellow: return "Amarilla"
        case .black: return "Negra"
        }
    }
}

/// Paper sizes. `custom` is used by pages whose size comes from an imported PDF page or image.
public enum PaperSize: String, CaseIterable, Sendable {
    case a4, letter, a5, legal, custom

    /// Portrait size in points (nil for `custom`).
    public var portraitSize: Size? {
        switch self {
        case .a4: return Size(width: 595.28, height: 841.89)
        case .letter: return Size(width: 612, height: 792)
        case .a5: return Size(width: 419.53, height: 595.28)
        case .legal: return Size(width: 612, height: 1008)
        case .custom: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .a4: return "A4"
        case .letter: return "Carta"
        case .a5: return "A5"
        case .legal: return "Legal"
        case .custom: return "Personalizado"
        }
    }

    /// The four sizes offered by the new-notebook sheet.
    public static let standard: [PaperSize] = [.a4, .letter, .a5, .legal]
}

public enum PaperOrientation: String, CaseIterable, Sendable {
    case portrait, landscape

    public var displayName: String { self == .portrait ? "Vertical" : "Horizontal" }
}

/// `paper_json`: `{template, color, size, orientation, margin, width, height}` (docs/SPEC.md "Data model").
/// `width`/`height` are the page size in points with the orientation applied; for standard sizes they always equal
/// the size table (the core recomputes them), for `custom` they are stored as given.
public struct PaperSpec: Hashable, Sendable {
    public var template: PaperTemplate
    public var color: PaperColor
    public var size: PaperSize
    public var orientation: PaperOrientation
    /// Margin line (ruled templates; ignored by others).
    public var margin: Bool
    public var width: Double
    public var height: Double

    /// A standard-size paper (width/height from the size table and the orientation).
    public init(template: PaperTemplate, color: PaperColor, size: PaperSize, orientation: PaperOrientation = .portrait,
                margin: Bool = false) {
        let s = size.portraitSize ?? PaperSize.a4.portraitSize!
        self.template = template
        self.color = color
        self.size = size == .custom ? .a4 : size
        self.orientation = orientation
        self.margin = margin
        self.width = orientation == .portrait ? s.width : s.height
        self.height = orientation == .portrait ? s.height : s.width
    }

    /// A custom-size paper (PDF page / image background): orientation derives from the size.
    public init(template: PaperTemplate, color: PaperColor, width: Double, height: Double, margin: Bool = false) {
        self.template = template
        self.color = color
        self.size = .custom
        self.orientation = width > height ? .landscape : .portrait
        self.margin = margin
        self.width = width
        self.height = height
    }

    /// Default of the new-notebook sheet: ruled-medium, organic, A4 portrait, no margin line.
    public static let `default` = PaperSpec(template: .ruledMedium, color: .organic, size: .a4)

    public var pageSize: Size { Size(width: width, height: height) }

    /// The same paper with another template/color/size/orientation, keeping what is not given. Changing a `custom`
    /// page's template keeps its size (a PDF page stays the PDF's size).
    public func with(template: PaperTemplate? = nil, color: PaperColor? = nil, size: PaperSize? = nil,
                     orientation: PaperOrientation? = nil, margin: Bool? = nil) -> PaperSpec {
        let t = template ?? self.template, c = color ?? self.color, m = margin ?? self.margin
        let newSize = size ?? self.size
        if newSize == .custom {
            var p = PaperSpec(template: t, color: c, width: width, height: height, margin: m)
            if let o = orientation, o != p.orientation { p = PaperSpec(template: t, color: c, width: height, height: width, margin: m) }
            return p
        }
        return PaperSpec(template: t, color: c, size: newSize, orientation: orientation ?? self.orientation, margin: m)
    }

    public var json: JSONValue {
        .object([
            "template": .string(template.rawValue), "color": .string(color.rawValue), "size": .string(size.rawValue),
            "orientation": .string(orientation.rawValue), "margin": .bool(margin),
            "width": .number(width), "height": .number(height),
        ])
    }

    /// Validates `paper_json`. Standard sizes get their width/height recomputed from the table.
    public init(json: JSONValue?) throws {
        let r = try JSONReader(json, "papel")
        let template = try r.enumValue("template", PaperTemplate.self)
        let color = try r.enumValue("color", PaperColor.self)
        let size = try r.enumValue("size", PaperSize.self)
        let margin = try r.bool("margin", default: false)
        if size == .custom {
            let w = try r.double("width", in: 1...14_400), h = try r.double("height", in: 1...14_400)
            self.init(template: template, color: color, width: w, height: h, margin: margin)
        } else {
            let o = try r.enumValue("orientation", PaperOrientation.self)
            self.init(template: template, color: color, size: size, orientation: o, margin: margin)
        }
    }
}
