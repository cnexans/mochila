import Foundation

/// Element kinds (`elements.kind`).
public enum ElementKind: String, CaseIterable, Sendable {
    case stroke, text, image
}

/// Pen tools (`data_json.tool` of strokes). Look per tool: docs/SPEC.md "Ink"; geometry: `InkGeometry` (Ink/).
public enum InkTool: String, CaseIterable, Sendable {
    case ballpoint, fountain, pencil, marker, highlighter

    public var displayName: String {
        switch self {
        case .ballpoint: return "Bolígrafo"
        case .fountain: return "Pluma"
        case .pencil: return "Lápiz"
        case .marker: return "Marcador"
        case .highlighter: return "Resaltador"
        }
    }
}

/// A fitted shape a stroke was converted into (`data_json.shape`): `{kind, params}`. `kind` ∈ `ShapeKind`;
/// `params` is kind-specific (defined by `ShapeFitter`, Ink/), kept verbatim by storage.
public struct StrokeShape: Hashable, Sendable {
    public var kind: String
    public var params: JSONValue

    public init(kind: String, params: JSONValue) { self.kind = kind; self.params = params }

    public var json: JSONValue { .object(["kind": .string(kind), "params": params]) }
}

/// `data_json` of a stroke: `{tool, color:"#RRGGBBAA", width, shape?}`.
public struct StrokeStyle: Hashable, Sendable {
    public var tool: InkTool
    /// `#RRGGBBAA` (uppercase).
    public var color: String
    /// Nominal width in points.
    public var width: Double
    public var shape: StrokeShape?
    /// Pencil grain seed carried by strokes that are not their original element (eraser pieces, duplicates, pastes,
    /// copied pages, imported notebooks): the stroke keeps the grain it was drawn with. nil → the element id's seed
    /// (`InkGeometry.seed(forElementId:)`). Stored as `"grain"`: 16 lowercase hex digits.
    public var grain: UInt64?

    public init(tool: InkTool, color: String, width: Double, shape: StrokeShape? = nil, grain: UInt64? = nil) {
        self.tool = tool
        self.color = RGBAColor(hex: color)?.hex ?? color
        self.width = width
        self.shape = shape
        self.grain = grain
    }

    /// `grain` as stored: 16 lowercase hex digits.
    public static func grainHex(_ seed: UInt64) -> String {
        let h = String(seed, radix: 16)
        return String(repeating: "0", count: 16 - h.count) + h
    }

    public var rgba: RGBAColor { RGBAColor(hex: color) ?? .black }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["tool": .string(tool.rawValue), "color": .string(color), "width": .number(width)]
        if let shape { o["shape"] = shape.json }
        if let grain { o["grain"] = .string(Self.grainHex(grain)) }
        return .object(o)
    }

    public init(json: JSONValue?) throws {
        let r = try JSONReader(json, "trazo")
        tool = try r.enumValue("tool", InkTool.self)
        let c = try r.string("color")
        guard let rgba = RGBAColor(hex: c) else { throw r.fail("color", "no es un color: \(c)") }
        color = rgba.hex
        width = try r.double("width", in: Limits.strokeWidthRange)
        if r.has("shape") {
            let s = try JSONReader(r.value("shape"), "trazo.shape")
            shape = StrokeShape(kind: try s.string("kind"), params: s.value("params") ?? .null)
        } else {
            shape = nil
        }
        if r.has("grain") {
            let g = try r.string("grain")
            guard g.utf8.count == 16, g.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let seed = UInt64(g, radix: 16) else { throw r.fail("grain", "no es una semilla") }
            grain = seed
        } else {
            grain = nil
        }
    }
}

/// One typeset formula cached in a text element (`math[]`): the SVG from MathJax (Math/) so rendering never needs
/// the engine. `width`/`height`/`depth` in points (depth = below the baseline).
public struct MathCache: Hashable, Sendable {
    public var tex: String
    public var display: Bool
    public var svg: String
    public var width: Double
    public var height: Double
    public var depth: Double

    public init(tex: String, display: Bool, svg: String, width: Double, height: Double, depth: Double) {
        self.tex = tex; self.display = display; self.svg = svg; self.width = width; self.height = height; self.depth = depth
    }

    public var json: JSONValue {
        .object(["tex": .string(tex), "display": .bool(display), "svg": .string(svg),
                 "width": .number(width), "height": .number(height), "depth": .number(depth)])
    }

    init(json: JSONValue?) throws {
        let r = try JSONReader(json, "fórmula")
        tex = try r.string("tex")
        display = try r.bool("display", default: false)
        svg = try r.string("svg")
        guard svg.utf8.count <= Limits.maxMathSVGBytes else { throw r.fail("svg", "demasiado grande") }
        width = try r.double("width", in: 0...Limits.maxCoordinate)
        height = try r.double("height", in: 0...Limits.maxCoordinate)
        depth = try r.double("depth", in: -Limits.maxCoordinate...Limits.maxCoordinate)
    }
}

public enum TextMode: String, CaseIterable, Sendable { case markdown, plain }
public enum TextFont: String, CaseIterable, Sendable { case system, serif, mono, hand }
public enum TextAlign: String, CaseIterable, Sendable { case left, center, right, justify }

/// `data_json` of a text element.
public struct TextData: Hashable, Sendable {
    public var frame: Rect
    public var markdown: String
    public var mode: TextMode
    public var font: TextFont
    public var size: Double
    /// `#RRGGBBAA`.
    public var color: String
    public var align: TextAlign
    public var math: [MathCache]

    public init(frame: Rect, markdown: String, mode: TextMode = .markdown, font: TextFont = .system, size: Double = 14,
                color: String = "#1C1C1EFF", align: TextAlign = .left, math: [MathCache] = []) {
        self.frame = frame; self.markdown = markdown; self.mode = mode; self.font = font; self.size = size
        self.color = RGBAColor(hex: color)?.hex ?? color
        self.align = align; self.math = math
    }

    public var json: JSONValue {
        .object(["frame": frame.json, "markdown": .string(markdown), "mode": .string(mode.rawValue),
                 "font": .string(font.rawValue), "size": .number(size), "color": .string(color),
                 "align": .string(align.rawValue), "math": .array(math.map(\.json))])
    }

    public init(json: JSONValue?) throws {
        let r = try JSONReader(json, "texto")
        frame = try r.rect("frame")
        markdown = try r.string("markdown")
        guard markdown.utf8.count <= Limits.maxTextBytes else { throw r.fail("markdown", "demasiado largo") }
        mode = r.has("mode") ? try r.enumValue("mode", TextMode.self) : .markdown
        font = r.has("font") ? try r.enumValue("font", TextFont.self) : .system
        size = r.has("size") ? try r.double("size", in: Limits.textSizeRange) : 14
        let c = r.has("color") ? try r.string("color") : "#1C1C1EFF"
        guard let rgba = RGBAColor(hex: c) else { throw r.fail("color", "no es un color: \(c)") }
        color = rgba.hex
        align = r.has("align") ? try r.enumValue("align", TextAlign.self) : .left
        math = r.has("math") ? try r.array("math").map { try MathCache(json: $0) } : []
        guard math.count <= Limits.maxFormulasPerText else {
            throw r.fail("math", "demasiadas fórmulas (máximo \(Limits.maxFormulasPerText))")
        }
        guard math.reduce(0, { $0 + $1.svg.utf8.count }) <= Limits.maxMathBytesPerText else {
            throw r.fail("math", "las fórmulas ocupan demasiado")
        }
    }

    /// The text with cached formulas whose SVG exceeds the parsing budget (`MathSVG.withinBudget`) left out, so they
    /// are typeset again or shown as TeX instead of stalling every renderer. Applied when an element is stored or
    /// imported.
    public func droppingOverBudgetMath() -> TextData {
        guard math.contains(where: { !MathSVG.withinBudget($0.svg) }) else { return self }
        var out = self
        out.math = math.filter { MathSVG.withinBudget($0.svg) }
        return out
    }

    /// Text indexed for search: Markdown stripped (TeX kept) in markdown mode, verbatim in plain mode.
    public var searchText: String {
        mode == .plain ? markdown : MarkdownPlain.plainText(markdown)
    }
}

/// `data_json` of an image element: `{frame, rotation (deg), crop?:{x,y,w,h} in image px, assetId}`.
public struct ImageData: Hashable, Sendable {
    public var frame: Rect
    /// Degrees, clockwise, about the frame center.
    public var rotation: Double
    /// Visible part of the image in image pixels; nil = whole image.
    public var crop: Rect?
    public var assetId: String

    public init(frame: Rect, rotation: Double = 0, crop: Rect? = nil, assetId: String) {
        self.frame = frame; self.rotation = rotation; self.crop = crop; self.assetId = assetId
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["frame": frame.json, "rotation": .number(rotation), "assetId": .string(assetId)]
        if let crop { o["crop"] = crop.json }
        return .object(o)
    }

    public init(json: JSONValue?) throws {
        let r = try JSONReader(json, "imagen")
        frame = try r.rect("frame")
        rotation = r.has("rotation") ? try r.double("rotation", in: -36_000...36_000) : 0
        crop = r.has("crop") ? try r.rect("crop") : nil
        assetId = try r.string("assetId")
        guard IDGenerator.isAssetID(assetId) else { throw r.fail("assetId", "no es un sha256") }
    }

    /// Axis-aligned bounds of the rotated frame.
    public var bounds: Rect {
        guard rotation.truncatingRemainder(dividingBy: 360) != 0 else { return frame }
        let c = frame.center
        let t = AffineTransform.translation(-c.x, -c.y)
            .concatenating(.rotation(rotation * .pi / 180))
            .concatenating(.translation(c.x, c.y))
        let corners = [Point(frame.minX, frame.minY), Point(frame.maxX, frame.minY),
                       Point(frame.maxX, frame.maxY), Point(frame.minX, frame.maxY)].map(t.apply)
        return Rect.bounding(corners)!
    }
}

/// What an element is.
public enum ElementContent: Hashable, Sendable {
    /// Style + LBS1 point blob (`StrokeBlob`).
    case stroke(StrokeStyle, blob: Data)
    case text(TextData)
    case image(ImageData)

    public var kind: ElementKind {
        switch self {
        case .stroke: return .stroke
        case .text: return .text
        case .image: return .image
        }
    }

    /// `data_json`.
    public var dataJSON: JSONValue {
        switch self {
        case .stroke(let s, _): return s.json
        case .text(let t): return t.json
        case .image(let i): return i.json
        }
    }

    /// Decoded points of a stroke (nil for text and images).
    public func strokePoints() throws -> [StrokePoint]? {
        guard case .stroke(_, let blob) = self else { return nil }
        return try StrokeBlob.decode(blob).points
    }

    public var strokeBlob: Data? {
        if case .stroke(_, let b) = self { return b }
        return nil
    }

    /// Asset referenced by the element (images).
    public var assetId: String? {
        if case .image(let i) = self { return i.assetId }
        return nil
    }

    /// A stroke from points (encoded to LBS1).
    public static func stroke(_ style: StrokeStyle, points: [StrokePoint]) throws -> ElementContent {
        .stroke(style, blob: try StrokeBlob.encode(points))
    }

    /// The content of element `id` for a copy with another id: a pencil stroke without its own `grain` gets `id`'s
    /// seed, so the copy keeps the grain it was drawn with. Others unchanged.
    public func keepingGrain(of id: String) -> ElementContent {
        guard case .stroke(var style, let blob) = self, style.tool == .pencil, style.grain == nil else { return self }
        style.grain = InkGeometry.seed(forElementId: id)
        return .stroke(style, blob: blob)
    }

    /// The content with over-budget cached formulas dropped (`TextData.droppingOverBudgetMath`); others unchanged.
    public func droppingOverBudgetMath() -> ElementContent {
        if case .text(let t) = self { return .text(t.droppingOverBudgetMath()) }
        return self
    }

    /// Validates and decodes stored/imported data.
    public init(kind: ElementKind, data: JSONValue?, strokeBlob: Data?) throws {
        switch kind {
        case .stroke:
            let style = try StrokeStyle(json: data)
            guard let blob = strokeBlob else { throw LibretaError(.invalid, "Trazo sin puntos") }
            let points = try StrokeBlob.decode(blob).points
            guard !points.isEmpty else { throw LibretaError(.invalid, "Trazo sin puntos") }
            self = .stroke(style, blob: blob)
        case .text: self = .text(try TextData(json: data))
        case .image: self = .image(try ImageData(json: data))
        }
    }

    /// Bounding box used for hit-testing and culling (`min_x…max_y` columns). Strokes: point bounds grown by
    /// `StrokeBounds.inflation(style)`; text: the frame; images: the rotated frame's bounds. The result is
    /// `extentStable`, so storing it as `min_x…max_y` and reading it back gives the same doubles.
    public func bounds() throws -> Rect {
        switch self {
        case .stroke(let style, let blob):
            let pts = try StrokeBlob.decode(blob).points
            guard let r = Rect.bounding(pts.map(\.point)) else { return .zero }
            return r.outsetBy(StrokeBounds.inflation(style)).extentStable
        case .text(let t): return t.frame.extentStable
        case .image(let i): return i.bounds.extentStable
        }
    }
}

/// Conservative half-extent added around stroke points for the stored bounds: 1.5 × width covers every tool
/// (fountain 1.6× width → 0.8, pencil tilt 3× → 1.5, highlighter chisel). Pinned by conformance.
public enum StrokeBounds {
    public static func inflation(_ style: StrokeStyle) -> Double { style.width * 1.5 }
}
