import Foundation
import LibretaCore
import Observation

/// Editor tools of the toolbar (docs/SPEC.md "UI": mano, bolígrafo, pluma, lápiz, marcador, resaltador, goma, lazo,
/// escritura a texto, formas, texto, fórmula, imagen). Fórmula and Imagen are actions, not modes.
enum EditorTool: String, CaseIterable, Identifiable, Codable {
    /// «Mano»: every pointer (Pencil, finger, mouse, trackpad) only scrolls and zooms; it never edits.
    case hand
    case ballpoint, fountain, pencil, marker, highlighter, eraser, lasso, handwriting, shapes, text

    var id: String { rawValue }

    /// The ink tool, for the pen tools (shapes draw with the ballpoint's look).
    var inkTool: InkTool? {
        switch self {
        case .ballpoint: return .ballpoint
        case .fountain: return .fountain
        case .pencil: return .pencil
        case .marker: return .marker
        case .highlighter: return .highlighter
        case .shapes, .handwriting: return .ballpoint
        default: return nil
        }
    }

    var drawsInk: Bool { inkTool != nil }

    /// Draw-and-hold (0.5 s still → a fitted shape) applies to the pens and to «Formas» without a chosen shape; never
    /// to «Escritura a texto» (letters become text, not lines or ellipses) nor to an explicit shape (it is dragged).
    func snapsOnHold(shapeKind: ShapeKind?) -> Bool {
        drawsInk && self != .handwriting && (self != .shapes || shapeKind == nil)
    }

    /// «Mano»: navigation only (no ink, lasso, text box, selection or hover nib; no contextual row).
    var navigatesOnly: Bool { self == .hand }

    var displayName: String {
        switch self {
        case .hand: return "Mano"
        case .ballpoint: return "Bolígrafo"
        case .fountain: return "Pluma"
        case .pencil: return "Lápiz"
        case .marker: return "Marcador"
        case .highlighter: return "Resaltador"
        case .eraser: return "Goma"
        case .lasso: return "Lazo"
        case .handwriting: return "Escritura a texto"
        case .shapes: return "Formas"
        case .text: return "Texto"
        }
    }

    /// Single-key shortcut on Mac / iPad hardware keyboards (docs/SPEC.md "Mac shortcuts").
    var shortcut: Character? {
        switch self {
        case .ballpoint: return "b"
        case .fountain: return "f"
        case .pencil: return "p"
        case .marker: return "m"
        case .highlighter: return "h"
        case .eraser: return "e"
        case .lasso: return "l"
        case .text: return "t"
        default: return nil
        }
    }

    static func forShortcut(_ c: Character) -> EditorTool? {
        allCases.first { $0.shortcut == Character(c.lowercased()) }
    }

    /// Accessibility label: name plus shortcut ("Bolígrafo (B)"); «Mano» says what it does (no letter: H is the
    /// highlighter; holding Space picks it for a while).
    var accessibilityLabel: String {
        if self == .hand { return "Mano: desplazar y ampliar" }
        return shortcut.map { "\(displayName) (\(String($0).uppercased()))" } ?? displayName
    }
}

/// Lasso modes.
enum LassoMode: String, CaseIterable, Codable {
    case freeform, rectangle
    var displayName: String { self == .freeform ? "Lazo libre" : "Rectangular" }
}

/// A saved pen: tool + color + width («Plumas favoritas»).
struct PenPreset: Codable, Hashable, Identifiable {
    var tool: EditorTool
    var color: String
    var width: Double
    var id: String { "\(tool.rawValue)|\(color)|\(width)" }
}

/// A named color.
struct NamedColor: Hashable, Identifiable {
    var name: String
    var hex: String
    var id: String { hex }
}

/// The 12-color palette and the default favorites (docs/mockups: Azul tinta, Azul, Rojo, Verde, Amarillo).
enum InkPalette {
    static let colors: [NamedColor] = [
        NamedColor(name: "Negro", hex: "#1C1C1E"),
        NamedColor(name: "Gris", hex: "#8E8E93"),
        NamedColor(name: "Azul tinta", hex: "#1F2A44"),
        NamedColor(name: "Azul", hex: "#2B59C3"),
        NamedColor(name: "Celeste", hex: "#4FA3D9"),
        NamedColor(name: "Verde", hex: "#2E7D4F"),
        NamedColor(name: "Verde lima", hex: "#8BC34A"),
        NamedColor(name: "Amarillo", hex: "#F4C842"),
        NamedColor(name: "Naranja", hex: "#E8833A"),
        NamedColor(name: "Rojo", hex: "#C8352E"),
        NamedColor(name: "Rosa", hex: "#E0679A"),
        NamedColor(name: "Violeta", hex: "#7A4BC8"),
    ]

    static let defaultFavorites = ["#1C1C1E", "#1F2A44", "#2B59C3", "#C8352E", "#2E7D4F", "#F4C842"]

    /// The papers' default inks (`PaperPalette.defaultInk`): stored as a color they mean «automático».
    static let defaultInks: Set<String> = Set(PaperColor.allCases.map { PaperPalette.colors(for: $0).defaultInk.hexRGB })

    static func isDefaultInk(_ hex: String) -> Bool { defaultInks.contains(String(hex.prefix(7)).uppercased()) }

    static func name(for hex: String) -> String {
        let key = String(hex.prefix(7)).uppercased()
        if let c = colors.first(where: { $0.hex == key }) { return c.name }
        if key == "#F5F5F5" { return "Blanco" }
        if key == "#F4C842" { return "Amarillo resaltador" }
        return "Color \(key)"
    }

    /// `#RRGGBB` (uppercase) of any accepted hex, nil if invalid.
    static func normalized(_ hex: String) -> String? {
        var s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        if !s.hasPrefix("#") { s = "#" + s }
        guard let c = RGBAColor(hex: s) else { return nil }
        return c.hexRGB
    }
}

/// Current tool and its settings. Persisted in UserDefaults (except under UI tests, which start from defaults).
@Observable
final class ToolState {
    var tool: EditorTool = .ballpoint {
        didSet {
            if tool != oldValue, !switchingTemporarily {
                // A tool picked while Space holds «Mano»: the tool before it is the one Space replaced.
                previousTool = heldTool ?? oldValue
                heldTool = nil
            }
            save()
        }
    }
    /// The tool before the current one (double-tap / squeeze «herramienta anterior»).
    private(set) var previousTool: EditorTool = .eraser
    /// While Space is held (temporary «Mano»): the tool to go back to on release; nil otherwise.
    private(set) var heldTool: EditorTool?
    @ObservationIgnored private var switchingTemporarily = false

    /// Space pressed: «Mano» until it is released (the previous tool and the saved tool are left alone). Nothing to do
    /// when «Mano» is already the tool.
    func beginTemporaryHand() {
        guard heldTool == nil, tool != .hand else { return }
        heldTool = tool
        switchingTemporarily = true
        tool = .hand
        switchingTemporarily = false
    }

    /// Space released: back to the tool it replaced — unless another tool was picked meanwhile.
    func endTemporaryHand() {
        guard let held = heldTool else { return }
        heldTool = nil
        guard tool == .hand else { return }
        switchingTemporarily = true
        tool = held
        switchingTemporarily = false
    }

    /// Width per ink tool (points).
    var widths: [String: Double] = [:] { didSet { save() } }
    /// Color per ink tool (`#RRGGBB`); nil = automatic (the paper's default ink: black, white on «Negra»).
    var colors: [String: String] = [:] { didSet { save() } }
    var favoriteColors: [String] = InkPalette.defaultFavorites { didSet { save() } }
    var recentColors: [String] = [] { didSet { save() } }
    var favoritePens: [PenPreset] = [] { didSet { save() } }
    var eraserMode: EraserMode = .stroke { didSet { save() } }
    var eraserSize: EraserSize = .m { didSet { save() } }
    var lassoMode: LassoMode = .freeform { didSet { save() } }
    var lassoFilter: LassoFilter = .all { didSet { save() } }
    var highlighterStraight = false { didSet { save() } }
    /// Formas: the shape the next drag draws; nil = fit the drawn ink (draw a rough shape).
    var shapeKind: ShapeKind? { didSet { save() } }
    /// 0…1 (0.5 = the tool's own profile).
    var stabilization = 0.5 { didSet { save() } }
    /// «Ajustar a los renglones»: on ruled paper a new text box's first baseline sits on a rule
    /// (`EditorModel.ruledTop`).
    var snapTextToRules = true { didSet { save() } }

    private let defaults: UserDefaults?
    private var loading = false
    static let defaultsKey = "libreta.tools.v1"

    /// `persist: false` for tests and UI tests.
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: Current pen

    var inkTool: InkTool? { tool.inkTool }

    func width(for tool: EditorTool) -> Double {
        guard let ink = tool.inkTool else { return 1 }
        return widths[tool.rawValue] ?? InkGeometry.widthPresets(for: ink)[1]
    }

    func setWidth(_ w: Double, for tool: EditorTool) {
        let r = InkGeometry.widthSliderRange
        guard w.isFinite else { return }
        widths[tool.rawValue] = min(max(w, r.lowerBound), r.upperBound)
    }

    var currentWidth: Double {
        get { width(for: tool) }
        set { setWidth(newValue, for: tool) }
    }

    /// Index of the preset matching the current width (0…2), nil for a custom width.
    var currentPresetIndex: Int? {
        guard let ink = tool.inkTool else { return nil }
        return InkGeometry.widthPresets(for: ink).firstIndex { abs($0 - currentWidth) < 0.001 }
    }

    /// The color the tool draws with on `paper` (`#RRGGBB`). A paper's default ink (near-black, or near-white on
    /// «Negra») counts as «automático»: it follows the paper, so black ink never lands on black paper.
    func color(for tool: EditorTool, paper: PaperColor) -> String {
        if let c = colors[tool.rawValue], !InkPalette.isDefaultInk(c) { return c }
        return automaticColor(for: tool, paper: paper)
    }

    /// What «automático» draws with on `paper`.
    func automaticColor(for tool: EditorTool, paper: PaperColor) -> String {
        tool == .highlighter ? "#F4C842" : PaperPalette.colors(for: paper).defaultInk.hexRGB
    }

    /// The explicit color of the current tool (nil = automatic).
    var explicitColor: String? { colors[tool.rawValue].flatMap { InkPalette.isDefaultInk($0) ? nil : $0 } }

    /// One color button of the tool options: the paper's default ink comes first and means «automático».
    struct Swatch: Equatable {
        var hex: String
        var automatic: Bool
    }

    /// The tool options' color buttons on `paper`: «automático» (the paper's ink: white on «Negra») then the
    /// favorites (default inks left out: the first button is them).
    func swatches(paper: PaperColor) -> [Swatch] {
        [Swatch(hex: automaticColor(for: tool, paper: paper), automatic: true)]
            + favoriteColors.filter { !InkPalette.isDefaultInk($0) && $0.uppercased() != automaticColor(for: tool, paper: paper) }
                .map { Swatch(hex: $0, automatic: false) }
    }

    /// Back to «automático» (the paper's default ink).
    func setAutomaticColor(for tool: EditorTool? = nil) {
        colors[(tool ?? self.tool).rawValue] = nil
    }

    func setColor(_ hex: String, for tool: EditorTool? = nil) {
        guard let c = InkPalette.normalized(hex) else { return }
        let t = tool ?? self.tool
        colors[t.rawValue] = c
        if !InkPalette.colors.contains(where: { $0.hex == c }) || !favoriteColors.contains(c) {
            var recent = recentColors.filter { $0 != c }
            recent.insert(c, at: 0)
            recentColors = Array(recent.prefix(8))
        }
    }

    /// The stroke style the current tool draws with (stored color: highlighter alpha applied).
    func strokeStyle(paper: PaperColor) -> StrokeStyle? {
        guard let ink = tool.inkTool else { return nil }
        let hex = color(for: tool, paper: paper)
        let rgba = RGBAColor(hex: hex) ?? .black
        return StrokeStyle(tool: ink, color: InkGeometry.storedColor(rgba, for: ink), width: width(for: tool))
    }

    // MARK: Favorite pens

    func saveCurrentPen(paper: PaperColor) {
        guard tool.drawsInk, tool != .shapes, tool != .handwriting else { return }
        let pen = PenPreset(tool: tool, color: color(for: tool, paper: paper), width: currentWidth)
        if !favoritePens.contains(pen) { favoritePens.append(pen) }
        if favoritePens.count > 8 { favoritePens.removeFirst(favoritePens.count - 8) }
    }

    func apply(_ pen: PenPreset) {
        tool = pen.tool
        colors[pen.tool.rawValue] = pen.color
        widths[pen.tool.rawValue] = pen.width
    }

    func removePen(_ pen: PenPreset) { favoritePens.removeAll { $0 == pen } }

    func switchToPrevious() { tool = previousTool }

    // MARK: Persistence

    private struct Stored: Codable {
        var tool: EditorTool
        var widths: [String: Double]
        var colors: [String: String]
        var favoriteColors: [String]
        var recentColors: [String]
        var favoritePens: [PenPreset]
        var eraserMode: String
        var eraserSize: String
        var lassoMode: LassoMode
        var lassoFilter: Int
        var highlighterStraight: Bool
        var shapeKind: String?
        var stabilization: Double
        /// Optional: settings saved before it existed decode with the default (on).
        var snapTextToRules: Bool?
    }

    private func save() {
        guard !loading, let defaults else { return }
        // A temporary «Mano» (Space held) is not remembered: the tool it replaced is.
        let s = Stored(tool: heldTool ?? tool, widths: widths, colors: colors, favoriteColors: favoriteColors, recentColors: recentColors,
                       favoritePens: favoritePens, eraserMode: eraserMode.rawValue, eraserSize: eraserSize.rawValue,
                       lassoMode: lassoMode, lassoFilter: lassoFilter.rawValue, highlighterStraight: highlighterStraight,
                       shapeKind: shapeKind?.rawValue, stabilization: stabilization,
                       snapTextToRules: snapTextToRules)
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    private func load() {
        guard let defaults, let data = defaults.data(forKey: Self.defaultsKey),
              let s = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        loading = true
        defer { loading = false }
        tool = s.tool
        widths = s.widths
        colors = s.colors
        favoriteColors = s.favoriteColors.isEmpty ? InkPalette.defaultFavorites : s.favoriteColors
        recentColors = s.recentColors
        favoritePens = s.favoritePens
        eraserMode = EraserMode(rawValue: s.eraserMode) ?? .stroke
        eraserSize = EraserSize(rawValue: s.eraserSize) ?? .m
        lassoMode = s.lassoMode
        lassoFilter = LassoFilter(rawValue: s.lassoFilter)
        highlighterStraight = s.highlighterStraight
        shapeKind = s.shapeKind.flatMap(ShapeKind.init(rawValue:))
        stabilization = s.stabilization
        snapTextToRules = s.snapTextToRules ?? true
    }
}
