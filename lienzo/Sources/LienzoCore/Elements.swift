import Foundation

/// How a note is drawn (`ItemContent.look`; nil = the plain card). Sticky notes, free text and diagram shapes are all
/// notes: they share the text, links, search, columns and connections, and one can be turned into another.
public enum ElementLook: String, Codable, CaseIterable, Sendable {
    /// Square of vivid color with large text; grows with it.
    case sticky
    /// Text without a card.
    case text
    case rectangle, pill, ellipse, diamond, parallelogram, hexagon, cylinder
    /// Cylinder lying on its side.
    case queue
    case cloud

    /// Shapes center their text and icon; sticky and text do not.
    public var isShape: Bool { self != .sticky && self != .text }

    /// Height of an element whose text fits, for its width (`h == nil`). `fontScale`: `TextScale.factor` of a text
    /// element (1 for every other look).
    public func minHeight(width w: Double, fontScale: Double = 1) -> Double {
        switch self {
        case .sticky: return w
        case .text: return 36 * fontScale
        case .pill: return 60
        case .rectangle, .parallelogram, .queue: return 84
        case .hexagon: return 96
        case .ellipse: return 100
        case .cylinder: return 112
        case .diamond, .cloud: return 120
        }
    }

    /// Share of the width and of the height taken by the text box inside the outline.
    public var textArea: (w: Double, h: Double) {
        switch self {
        case .sticky, .text, .rectangle: return (1, 1)
        case .pill: return (0.84, 1)
        case .ellipse: return (0.76, 0.76)
        case .diamond: return (0.62, 0.6)
        case .parallelogram, .hexagon: return (0.76, 1)
        case .cylinder: return (1, 0.72)
        case .queue: return (0.8, 1)
        case .cloud: return (0.72, 0.68)
        }
    }

    /// Height estimated for a text, before it is drawn. `icon`: one goes above the text. `fontScale`: a text element
    /// drawn at another size (`TextScale.factor`) has its letters, lines and padding scaled by it; other looks ignore it.
    public func estimatedHeight(text: String, width w: Double, icon: Bool, fontScale: Double = 1) -> Double {
        let k = self == .text ? fontScale : 1
        let (char, line, pad): (Double, Double, Double) = self == .sticky ? (8.8, 22, 32) : self == .text ? (10.4 * k, 27 * k, 9 * k) : (7.2, 18, 24)
        let perLine = max(4, ((w * textArea.w - pad) / char).rounded(.down))
        let lines = MarkdownText.lines(text).reduce(0.0) { $0 + max(1, ceil(Double($1.count) / perLine)) }
        let content = pad + lines * line + (icon ? 40 : 0)
        return max(minHeight(width: w, fontScale: k), (content / textArea.h).rounded(.up))
    }
}

/// Size of the letters of a text element (`ItemContent.fontSize`, board units at 100 % zoom; nil = `defaultFontSize`).
/// Dragging the corner of a text element scales its letters and its width together, as in Excalidraw, so the text
/// wraps the same way; its side handle changes only the width. Only `text` elements store a size.
public enum TextScale {
    public static let defaultFontSize: Double = 18
    public static let minFontSize: Double = 8
    public static let maxFontSize: Double = 400
    /// Width limits of a text element while it is resized in the apps (a scaled heading may be wider than a card).
    public static let minWidth: Double = 40
    public static let maxWidth: Double = 4000

    /// How much bigger than the default the letters are drawn (1 = default).
    public static func factor(_ fontSize: Double?) -> Double { (fontSize ?? defaultFontSize) / defaultFontSize }

    /// One decimal: what is stored.
    static func rounded(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    /// The stored form of a size given by the user or an agent: rounded to 0.1, nil for the default. Throws `invalid`
    /// outside `minFontSize`…`maxFontSize`.
    public static func validated(_ v: Double) throws -> Double? {
        guard v.isFinite, v >= minFontSize, v <= maxFontSize else {
            throw LienzoError(.invalid, "fontSize must be between \(Int(minFontSize)) and \(Int(maxFontSize)) (got \(v))",
                              hint: "the default is \(Int(defaultFontSize)); 'default' resets it")
        }
        let r = rounded(v)
        return r == defaultFontSize ? nil : r
    }

    /// The size a card read from an archive or another device keeps: clamped into range and rounded, nil for the
    /// default, for a value that is not finite, and for a note that is not a text element.
    public static func sanitized(_ v: Double?, look: String?) -> Double? {
        guard let v, v.isFinite, look == ElementLook.text.rawValue else { return nil }
        let r = rounded(min(max(v, minFontSize), maxFontSize))
        return r == defaultFontSize ? nil : r
    }

    /// Width of a new text element of `preset` width whose letters are `fontSize` (unvalidated): the preset width
    /// scaled with the letters, so it wraps where a default-size one would; whole units, within `minWidth`…`maxWidth`.
    public static func width(_ presetWidth: Double, fontSize: Double?) -> Double {
        guard let fontSize, fontSize.isFinite, fontSize > 0 else { return presetWidth }
        return min(max((presetWidth * factor(fontSize)).rounded(), minWidth), maxWidth)
    }

    /// Result of dragging the corner of a text element.
    public struct Scaled: Hashable, Sendable {
        /// New width (whole units).
        public var width: Double
        /// New size; nil = the default.
        public var fontSize: Double?
        /// `width` over the starting width: what a stored height is multiplied by.
        public var factor: Double
    }

    /// Corner drag of a text element that was `width` × `height` with `fontSize`, to a box of `toWidth` × `toHeight`:
    /// the larger of both ratios wins, limited so the size stays within `minFontSize`…`maxFontSize` and the width
    /// within `minWidth`…`maxWidth`.
    public static func scaled(width: Double, height: Double, fontSize: Double?, toWidth: Double, toHeight: Double) -> Scaled {
        let size = fontSize ?? defaultFontSize
        guard width > 0, height > 0, size > 0 else { return Scaled(width: width, fontSize: fontSize, factor: 1) }
        var k = max(toWidth / width, toHeight / height)
        if !k.isFinite { k = 1 }
        let lo = max(minFontSize / size, minWidth / width), hi = min(maxFontSize / size, maxWidth / width)
        k = min(hi, max(lo, k))
        let w = (width * k).rounded()
        let f = rounded(min(max(size * w / width, minFontSize), maxFontSize))
        return Scaled(width: w, fontSize: f == defaultFontSize ? nil : f, factor: w / width)
    }
}

/// Outline of a shape in a box, in absolute coordinates: M (2 numbers), L (2), C (6) and Z (0) commands.
public struct ElementPath: Hashable, Sendable {
    public struct Command: Hashable, Sendable {
        public let op: Character
        public let values: [Double]
        public init(_ op: Character, _ values: [Double] = []) { self.op = op; self.values = values }
    }

    public var commands: [Command]

    public init(_ commands: [Command]) { self.commands = commands }

    /// Parses the generated icon paths (only M, L, C and Z, absolute, separated by spaces).
    init(parsing d: String) {
        var commands: [Command] = []
        var op: Character?
        var values: [Double] = []
        func flush() { if let op { commands.append(Command(op, values)) } }
        for token in d.split(separator: " ") {
            if let v = Double(token) { values.append(v) } else { flush(); op = token.first; values = [] }
        }
        flush()
        self.commands = commands
    }
}

/// Icons an element may show, by name (`ItemContent.icon`), drawn for Lienzo (`elements/icons`) in a 48 × 48 box: lines
/// 2 wide with round ends over an optional tint, the same color at `tintOpacity`.
public enum ElementIcon {
    public static let box: Double = 48
    public static let tintOpacity = 0.18
    public static var names: [String] { generated.keys.sorted() }
    /// Nil for a name this version does not know: the element is drawn without icon.
    public static func path(_ name: String) -> ElementPath? { paths[name] }
    /// Areas filled under the lines.
    public static func tint(_ name: String) -> ElementPath? { tints[name] }
    private static let tints = generatedTints.mapValues { ElementPath(parsing: $0) }
    private static let paths = generated.mapValues { ElementPath(parsing: $0) }
}

extension ElementLook {
    /// Slant of a parallelogram and corner of a hexagon, inside a box.
    private static func slant(_ w: Double, _ h: Double) -> Double { min(w * 0.18, h * 0.5) }
    /// Half the depth of the lid of a cylinder.
    private static func lid(_ along: Double) -> Double { min(along * 0.14, 14) }

    /// Outline to fill and stroke, and lines only stroked over it (the lid of a cylinder). `scale`: points per board unit.
    public func paths(width w: Double, height h: Double, scale: Double = 1) -> (outline: ElementPath, detail: ElementPath?) {
        typealias C = ElementPath.Command
        let k = 0.5522847498307936
        func rounded(_ r: Double) -> ElementPath {
            let c = r * (1 - k)
            return ElementPath([C("M", [r, 0]), C("L", [w - r, 0]), C("C", [w - c, 0, w, c, w, r]), C("L", [w, h - r]),
                                C("C", [w, h - c, w - c, h, w - r, h]), C("L", [r, h]), C("C", [c, h, 0, h - c, 0, h - r]),
                                C("L", [0, r]), C("C", [0, c, c, 0, r, 0]), C("Z")])
        }
        func polygon(_ p: [(Double, Double)]) -> ElementPath {
            ElementPath(p.enumerated().map { C($0.offset == 0 ? "M" : "L", [$0.element.0, $0.element.1]) } + [C("Z")])
        }
        switch self {
        case .text, .rectangle: return (rounded(min(10 * scale, min(w, h) / 2)), nil)
        case .sticky: return (rounded(min(3 * scale, min(w, h) / 2)), nil)
        case .pill: return (rounded(min(w, h) / 2), nil)
        case .ellipse:
            let a = w / 2, b = h / 2
            return (ElementPath([C("M", [w, b]), C("C", [w, b + k * b, a + k * a, h, a, h]), C("C", [a - k * a, h, 0, b + k * b, 0, b]),
                                 C("C", [0, b - k * b, a - k * a, 0, a, 0]), C("C", [a + k * a, 0, w, b - k * b, w, b]), C("Z")]), nil)
        case .diamond: return (polygon([(w / 2, 0), (w, h / 2), (w / 2, h), (0, h / 2)]), nil)
        case .parallelogram:
            let s = Self.slant(w, h)
            return (polygon([(s, 0), (w, 0), (w - s, h), (0, h)]), nil)
        case .hexagon:
            let s = Self.slant(w, h)
            return (polygon([(s, 0), (w - s, 0), (w, h / 2), (w - s, h), (s, h), (0, h / 2)]), nil)
        case .cylinder:
            let a = w / 2, r = min(Self.lid(h / scale) * scale, h / 2)
            return (ElementPath([C("M", [0, r]), C("C", [0, r - k * r, a - k * a, 0, a, 0]), C("C", [a + k * a, 0, w, r - k * r, w, r]),
                                 C("L", [w, h - r]), C("C", [w, h - r + k * r, a + k * a, h, a, h]), C("C", [a - k * a, h, 0, h - r + k * r, 0, h - r]), C("Z")]),
                    ElementPath([C("M", [0, r]), C("C", [0, r + k * r, a - k * a, 2 * r, a, 2 * r]), C("C", [a + k * a, 2 * r, w, r + k * r, w, r])]))
        case .queue:
            let b = h / 2, r = min(Self.lid(w / scale) * scale, w / 2)
            return (ElementPath([C("M", [r, 0]), C("L", [w - r, 0]), C("C", [w - r + k * r, 0, w, b - k * b, w, b]), C("C", [w, b + k * b, w - r + k * r, h, w - r, h]),
                                 C("L", [r, h]), C("C", [r - k * r, h, 0, b + k * b, 0, b]), C("C", [0, b - k * b, r - k * r, 0, r, 0]), C("Z")]),
                    ElementPath([C("M", [w - r, 0]), C("C", [w - r - k * r, 0, w - 2 * r, b - k * b, w - 2 * r, b]), C("C", [w - 2 * r, b + k * b, w - r - k * r, h, w - r, h])]))
        case .cloud:
            func at(_ p: [Double]) -> [Double] { p.enumerated().map { $0.offset % 2 == 0 ? $0.element * w : $0.element * h } }
            return (ElementPath([C("M", at([0.24, 1])), C("C", at([0.09, 1, 0, 0.87, 0, 0.7])), C("C", at([0, 0.53, 0.09, 0.4, 0.2, 0.4])),
                                 C("C", at([0.2, 0.17, 0.33, 0, 0.5, 0])), C("C", at([0.65, 0, 0.77, 0.11, 0.81, 0.29])),
                                 C("C", at([0.92, 0.31, 1, 0.45, 1, 0.64])), C("C", at([1, 0.85, 0.9, 1, 0.76, 1])), C("Z")]), nil)
        }
    }

    /// Whether arrows stop at the outline instead of at the box.
    var hasOwnBorder: Bool {
        switch self {
        case .sticky, .text, .rectangle, .cylinder, .queue: return false
        case .pill, .ellipse, .diamond, .parallelogram, .hexagon, .cloud: return true
        }
    }

    /// Whether a point is inside the outline of a `w` × `h` box, measured from its center.
    func contains(x: Double, y: Double, width w: Double, height h: Double) -> Bool {
        let a = w / 2, b = h / 2, ax = abs(x), ay = abs(y)
        guard ax <= a, ay <= b, a > 0, b > 0 else { return false }
        switch self {
        case .sticky, .text, .rectangle, .cylinder, .queue: return true
        case .pill:
            let r = min(a, b), dx = max(0, ax - (a - r)), dy = max(0, ay - (b - r))
            return dx * dx + dy * dy <= r * r
        case .ellipse: return (x / a) * (x / a) + (y / b) * (y / b) <= 1
        case .diamond: return ax / a + ay / b <= 1
        case .hexagon: return ax <= a - Self.slant(w, h) * (ay / b)
        case .parallelogram:
            // The top side starts `slant` further right than the bottom one.
            let shift = Self.slant(w, h) * (b - y) / h
            return x >= -a + shift && x <= a - (Self.slant(w, h) - shift)
        case .cloud:
            let u = ax / a, v = ay / b
            return u * u * u + v * v * v <= 1
        }
    }
}

/// An entry of the «Elementos» panel: a look with an icon and a starting width. `id` is what the CLI, plans and MCP call
/// `element`; a card stores only the look and the icon.
public struct ElementPreset: Hashable, Identifiable, Sendable {
    public let id: String
    /// Name shown by the apps (Spanish).
    public let title: String
    public let group: String
    /// Nil: the plain note.
    public let look: ElementLook?
    public let icon: String?
    public let width: Double
    let keywords: String

    /// Every element, in the order of the panel.
    public static var all: [ElementPreset] { generated }
    public static var groups: [(id: String, title: String)] { generatedGroups }
    public static var ids: [String] { generated.map(\.id) }

    public static func named(_ raw: String) -> ElementPreset? {
        let id = raw.trimmingCharacters(in: .whitespaces).lowercased()
        return generated.first { $0.id == id }
    }

    /// `named`, or an `invalid` error that lists the elements.
    public static func required(_ raw: String) throws -> ElementPreset {
        guard let preset = named(raw) else {
            throw LienzoError(.invalid, "unknown element '\(raw)'", hint: ids.joined(separator: ", "))
        }
        return preset
    }

    /// Elements whose name, id or keywords contain every word of `query` (case and accents ignored).
    public static func search(_ query: String) -> [ElementPreset] {
        func folded(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        let words = folded(query).split(whereSeparator: \.isWhitespace)
        return generated.filter { e in
            let text = folded("\(e.title) \(e.id) \(e.keywords)")
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// Content of a new card of this element.
    public func content(text: String) -> ItemContent {
        var c = ItemContent.note(text)
        c.look = look?.rawValue
        c.icon = icon
        return c
    }
}

extension ItemContent {
    /// The look of a note; nil for the plain card and for a look this version does not know.
    public var elementLook: ElementLook? { look.flatMap(ElementLook.init(rawValue:)) }
}

extension Item {
    /// The catalogue entry this note matches (nil for other cards).
    public var element: ElementPreset? {
        guard kind == .note else { return nil }
        return ElementPreset.all.first { $0.look?.rawValue == content.look && $0.icon == content.icon }
    }

    /// The look of a note, nil for a plain note and for the other cards.
    public var look: ElementLook? { kind == .note ? content.elementLook : nil }

    /// Size of the letters of a text element relative to the default (`TextScale.factor`); 1 for every other card.
    public var fontScale: Double { look == .text ? TextScale.factor(content.fontSize) : 1 }
}
