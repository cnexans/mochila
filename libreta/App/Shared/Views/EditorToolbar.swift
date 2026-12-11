import LibretaCore
import SwiftUI

extension EditorTool {
    var icon: AppIcon {
        switch self {
        case .hand: return .hand
        case .ballpoint: return .ballpoint
        case .fountain: return .fountain
        case .pencil: return .pencil
        case .marker: return .marker
        case .highlighter: return .highlighter
        case .eraser: return .eraser
        case .lasso: return .lasso
        case .handwriting: return .handwriting
        case .shapes: return .shapes
        case .text: return .text
        }
    }
}

/// The tool group (docs/mockups: bolígrafo … imagen). `onFormula` / `onImage` are the two action buttons.
struct ToolGroupView: View {
    @Bindable var tools: ToolState
    var compact = false
    var onFormula: () -> Void
    var onImage: () -> Void
    var onToolChosen: (EditorTool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(EditorTool.allCases) { tool in
                button(tool.icon, label: tool.accessibilityLabel, id: AccessibilityID.tool(tool.rawValue), selected: tools.tool == tool) {
                    tools.tool = tool
                    onToolChosen(tool)
                }
            }
            button(.formula, label: "Fórmula", id: AccessibilityID.tool("formula"), selected: false, action: onFormula)
            button(.image, label: "Imagen", id: AccessibilityID.tool("image"), selected: false, action: onImage)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.segmentBackground))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Herramientas")
    }

    private func button(_ icon: AppIcon, label: String, id: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon: icon, size: 18)
                .frame(width: compact ? 30 : 34, height: compact ? 30 : 34)
                .foregroundStyle(selected ? Theme.accent : Theme.primaryText)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.card : .clear)
                    .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// The contextual row under the toolbar: widths, colors and palette for pens; modes for eraser and lasso; shape
/// kinds; text style (docs/SPEC.md "Editor": tool bar + contextual row).
struct ContextualToolRow: View {
    @Bindable var tools: ToolState
    let editor: EditorModel
    var paper: PaperColor

    var body: some View {
        HStack(spacing: 4) {
            switch tools.tool {
            // «Mano» has no options (docs/SPEC.md "UI": no contextual row).
            case .hand: EmptyView()
            case .eraser: eraserOptions
            case .lasso: lassoOptions
            case .text: textOptions
            case .handwriting:
                Text(ToolHints.handwriting)
                    .scaledFont(12, relativeTo: .subheadline).foregroundStyle(Theme.secondaryText)
                separator
                widths
                separator
                colors
            default:
                if tools.tool == .shapes { shapeOptions; separator }
                widths
                separator
                colors
                if tools.tool == .highlighter {
                    separator
                    Toggle("Línea recta", isOn: $tools.highlighterStraight)
                        .toggleStyle(.button)
                        .accessibilityIdentifier(AccessibilityID.highlighterStraight)
                }
                separator
                favoritePens
            }
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Opciones de la herramienta")
    }

    private var separator: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 26).padding(.horizontal, 8).accessibilityHidden(true)
    }

    // MARK: Widths

    private var widths: some View {
        let presets = InkGeometry.widthPresets(for: tools.tool.inkTool ?? .ballpoint)
        let names = ["Grosor fino", "Grosor medio", "Grosor grueso"]
        return HStack(spacing: 2) {
            ForEach(Array(presets.enumerated()), id: \.offset) { i, w in
                let selected = tools.currentPresetIndex == i
                Button { tools.currentWidth = w } label: {
                    Circle().fill(Theme.primaryText)
                        .frame(width: [4.0, 7, 11][i], height: [4.0, 7, 11][i])
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Theme.toolSelected : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(names[i]) (\(Self.points(w)))")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(AccessibilityID.width(i))
            }
            WidthSliderButton(tools: tools)
        }
    }

    static func points(_ w: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.maximumFractionDigits = 1
        return (f.string(from: NSNumber(value: w)) ?? "\(w)") + " pt"
    }

    // MARK: Colors

    private var colors: some View {
        let current = tools.color(for: tools.tool, paper: paper).uppercased()
        let automatic = tools.explicitColor == nil
        return HStack(spacing: 2) {
            ForEach(Array(tools.swatches(paper: paper).enumerated()), id: \.offset) { i, swatch in
                let selected = swatch.automatic ? automatic : (!automatic && current == swatch.hex.uppercased())
                Button { swatch.automatic ? pickAutomatic() : pick(swatch.hex) } label: {
                    Circle().fill(Theme.color(hex: swatch.hex))
                        .frame(width: 22, height: 22)
                        // A visible edge in dark mode too (a black or white swatch on the bar).
                        .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                        .overlay(Circle().stroke(selected ? Theme.accent : .clear, lineWidth: 2).padding(-3))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(swatch.automatic ? "Automático: \(InkPalette.name(for: swatch.hex)) en este papel" : InkPalette.name(for: swatch.hex))
                .accessibilityLabel(swatch.automatic ? "Automático (\(InkPalette.name(for: swatch.hex)))" : InkPalette.name(for: swatch.hex))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(AccessibilityID.color(i))
            }
            PaletteButton(tools: tools, onPick: pick)
        }
    }

    private func pickAutomatic() {
        tools.setAutomaticColor()
        if editor.selection != nil { editor.recolorSelection(tools.automaticColor(for: tools.tool, paper: paper)) }
    }

    private func pick(_ hex: String) {
        tools.setColor(hex)
        if editor.selection != nil { editor.recolorSelection(hex) }
    }

    // MARK: Favorite pens

    private var favoritePens: some View {
        HStack(spacing: 2) {
            ForEach(Array(tools.favoritePens.enumerated()), id: \.element.id) { i, pen in
                Button { tools.apply(pen) } label: {
                    ZStack {
                        IconView(icon: pen.tool.icon, size: 16).foregroundStyle(Theme.color(hex: pen.color))
                    }
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pluma favorita: \(pen.tool.displayName) \(InkPalette.name(for: pen.color)) \(Self.points(pen.width))")
                .accessibilityIdentifier(AccessibilityID.favoritePen(i))
                .contextMenu { Button("Quitar de favoritas", role: .destructive) { tools.removePen(pen) } }
            }
            Button { tools.saveCurrentPen(paper: paper) } label: {
                Image(systemName: "star").frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Guardar como pluma favorita")
            .accessibilityLabel("Guardar como pluma favorita")
            .accessibilityIdentifier(AccessibilityID.saveFavoritePen)
        }
    }

    // MARK: Eraser

    private var eraserOptions: some View {
        HStack(spacing: 12) {
            Picker("Modo de goma", selection: $tools.eraserMode) {
                ForEach(EraserMode.allCases, id: \.self) { m in
                    Text(m.displayName).tag(m).accessibilityIdentifier(AccessibilityID.eraserMode(m.rawValue))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)
            .accessibilityLabel("Modo de goma")
            Picker("Tamaño de goma", selection: $tools.eraserSize) {
                ForEach(EraserSize.allCases, id: \.self) { s in
                    Text(s.displayName).tag(s).accessibilityIdentifier(AccessibilityID.eraserSize(s.rawValue))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 250)
            .accessibilityLabel("Tamaño de goma")
        }
    }

    // MARK: Lasso

    private var lassoOptions: some View {
        HStack(spacing: 12) {
            Picker("Modo de lazo", selection: $tools.lassoMode) {
                ForEach(LassoMode.allCases, id: \.self) { m in
                    Text(m.displayName).tag(m).accessibilityIdentifier(AccessibilityID.lassoMode(m.rawValue))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .accessibilityLabel("Modo de lazo")
            ForEach([(LassoFilter.strokes, "Trazos", "strokes"), (.highlighter, "Resaltador", "highlighter"),
                     (.text, "Texto", "text"), (.images, "Imágenes", "images")], id: \.2) { item in
                Toggle(item.1, isOn: Binding(
                    get: { tools.lassoFilter.contains(item.0) },
                    set: { on in if on { tools.lassoFilter.insert(item.0) } else { tools.lassoFilter.remove(item.0) } }))
                    .toggleStyle(.button)
                    .accessibilityIdentifier(AccessibilityID.lassoFilter(item.2))
            }
            Button("Seleccionar todo") { editor.selectAll() }
                .accessibilityIdentifier(AccessibilityID.selectionAction("selectAll"))
        }
    }

    // MARK: Shapes

    private var shapeOptions: some View {
        Picker("Forma", selection: $tools.shapeKind) {
            Text("Ajustar al trazo").tag(ShapeKind?.none)
            ForEach([ShapeKind.line, .arrow, .rectangle, .ellipse, .triangle], id: \.self) { k in
                Text(k.displayName).tag(ShapeKind?.some(k))
            }
        }
        .labelsHidden()
        .frame(width: 170)
        .accessibilityLabel("Forma")
        .accessibilityIdentifier(AccessibilityID.shapeKind("picker"))
    }

    // MARK: Text

    private var textOptions: some View {
        TextStyleControls(editor: editor, tools: tools, paper: paper)
    }
}

/// Font, size, alignment and color of the selected text box (or of the one being typed).
struct TextStyleControls: View {
    let editor: EditorModel
    let tools: ToolState
    var paper: PaperColor

    private var target: (id: String, pageId: String, data: TextData)? {
        if let s = editor.selection, s.ids.count == 1, let e = editor.element(s.ids[0], pageId: s.pageId),
           case .text(let d) = e.content { return (e.id, s.pageId, d) }
        return nil
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(target == nil ? ToolHints.text : "Texto seleccionado")
                .scaledFont(12, relativeTo: .subheadline).foregroundStyle(Theme.secondaryText)
            if target == nil {
                SnapToRulesToggle(tools: tools)
            }
            if let t = target {
                Picker("Letra", selection: Binding(get: { t.data.font }, set: { f in editor.restyleText(t.id, pageId: t.pageId) { $0.font = f } })) {
                    Text("Sistema").tag(TextFont.system)
                    Text("Serif").tag(TextFont.serif)
                    Text("Mono").tag(TextFont.mono)
                    Text("Manuscrita").tag(TextFont.hand)
                }
                .labelsHidden().frame(width: 120).accessibilityLabel("Letra")
                Stepper("\(Int(t.data.size)) pt", onIncrement: {
                    editor.restyleText(t.id, pageId: t.pageId) { $0.size = min($0.size + 2, 96) }
                }, onDecrement: {
                    editor.restyleText(t.id, pageId: t.pageId) { $0.size = max($0.size - 2, 8) }
                })
                .accessibilityLabel("Tamaño de letra")
                Picker("Alineación", selection: Binding(get: { t.data.align }, set: { a in editor.restyleText(t.id, pageId: t.pageId) { $0.align = a } })) {
                    Image(systemName: "text.alignleft").tag(TextAlign.left).accessibilityLabel("Izquierda")
                    Image(systemName: "text.aligncenter").tag(TextAlign.center).accessibilityLabel("Centro")
                    Image(systemName: "text.alignright").tag(TextAlign.right).accessibilityLabel("Derecha")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 120).accessibilityLabel("Alineación")
                Toggle("Markdown", isOn: Binding(get: { t.data.mode == .markdown },
                                                 set: { on in editor.restyleText(t.id, pageId: t.pageId) { $0.mode = on ? .markdown : .plain } }))
                    .toggleStyle(.button)
                    .help("Desactivado: «Texto simple»")
            }
        }
    }
}

/// «Ajustar a los renglones» (text tool options): new text boxes on ruled paper put their first baseline on the rule
/// under the click or tap (`EditorModel.ruledTop`).
struct SnapToRulesToggle: View {
    @Bindable var tools: ToolState

    var body: some View {
        Toggle(isOn: $tools.snapTextToRules) {
            Label("Ajustar a los renglones", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        .toggleStyle(.button)
        .accessibilityLabel("Ajustar a los renglones")
        .accessibilityHint("En papel rayado, el texto nuevo se apoya en el renglón")
        .accessibilityIdentifier(AccessibilityID.textSnapToRules)
        .help("En papel rayado, el texto nuevo se apoya en el renglón")
    }
}

/// Width slider popover (0,2–24 pt).
struct WidthSliderButton: View {
    @Bindable var tools: ToolState
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            // A 44 pt target (round 5: the audit measured the bare digits, 34 × 14,5 pt): the clear background makes
            // the whole frame the button's.
            Text(ContextualToolRow.points(tools.currentWidth)).scaledFont(12, relativeTo: .subheadline).monospacedDigit()
                .frame(minWidth: 48, minHeight: 44)
                .background(Color.white.opacity(0.001))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Grosor: \(ContextualToolRow.points(tools.currentWidth))")
        .popover(isPresented: $shown) {
            VStack(alignment: .leading) {
                Text("Grosor").font(.headline)
                Slider(value: Binding(get: { tools.currentWidth }, set: { tools.currentWidth = ($0 * 10).rounded() / 10 }),
                       in: InkGeometry.widthSliderRange)
                    .frame(width: 220)
                    .accessibilityLabel("Grosor")
                Text(ContextualToolRow.points(tools.currentWidth)).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .padding(16)
        }
    }
}

/// «Más colores»: the 12-color palette, recent colors, a custom color (HSB picker + hex), and favorites editing.
struct PaletteButton: View {
    @Bindable var tools: ToolState
    var onPick: (String) -> Void
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Circle()
                .fill(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center))
                .frame(width: 22, height: 22)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Más colores")
        .accessibilityIdentifier(AccessibilityID.palette)
        .popover(isPresented: $shown) {
            PaletteView(tools: tools) { hex in onPick(hex); shown = false }
        }
    }
}

struct PaletteView: View {
    @Bindable var tools: ToolState
    var onPick: (String) -> Void
    @State private var hex = ""
    @State private var custom: Color = .black

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paleta").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 8), count: 6), spacing: 8) {
                ForEach(Array(InkPalette.colors.enumerated()), id: \.offset) { i, c in
                    Button { onPick(c.hex) } label: {
                        Circle().fill(Theme.color(hex: c.hex)).frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Theme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(c.name)
                    .accessibilityIdentifier(AccessibilityID.paletteColor(i))
                    .contextMenu {
                        Button("Añadir a favoritos") {
                            if !tools.favoriteColors.contains(c.hex) { tools.favoriteColors.append(c.hex) }
                        }
                    }
                }
            }
            if !tools.recentColors.isEmpty {
                Text("Recientes").font(.subheadline).foregroundStyle(Theme.secondaryText)
                HStack(spacing: 8) {
                    ForEach(tools.recentColors, id: \.self) { h in
                        Button { onPick(h) } label: {
                            Circle().fill(Theme.color(hex: h)).frame(width: 24, height: 24)
                                .overlay(Circle().stroke(Theme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(InkPalette.name(for: h))
                    }
                }
            }
            Divider()
            Text("Personalizado").font(.subheadline).foregroundStyle(Theme.secondaryText)
            HStack {
                ColorPicker("Color", selection: $custom, supportsOpacity: false)
                    .labelsHidden()
                    .accessibilityLabel("Elegir color personalizado")
                Button("Usar") { if let h = Self.hex(custom) { onPick(h) } }
                TextField("#RRGGBB", text: $hex)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .onSubmit { if let h = InkPalette.normalized(hex) { onPick(h) } }
                    .accessibilityLabel("Color hexadecimal")
            }
            Divider()
            HStack {
                Text("Favoritos").font(.subheadline).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button("Restablecer") { tools.favoriteColors = InkPalette.defaultFavorites }.controlSize(.small)
            }
            HStack(spacing: 6) {
                ForEach(tools.favoriteColors, id: \.self) { h in
                    Circle().fill(Theme.color(hex: h)).frame(width: 20, height: 20)
                        .contextMenu { Button("Quitar", role: .destructive) { tools.favoriteColors.removeAll { $0 == h } } }
                        .accessibilityLabel(InkPalette.name(for: h))
                }
            }
        }
        .padding(16)
        .frame(width: 290)
    }

    static func hex(_ color: Color) -> String? {
        guard let cg = color.cgColor, let srgb = cg.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = srgb.components, c.count >= 3 else { return nil }
        return String(format: "#%02X%02X%02X", Int((c[0] * 255).rounded()), Int((c[1] * 255).rounded()), Int((c[2] * 255).rounded()))
    }
}

/// Instructions shown in the tools' contextual row, worded per platform (a click on the Mac, a touch and the Apple
/// Pencil on the iPad; «lápiz» is also the name of the Lápiz tool, so the device is named). Like Android's, they use
/// the voseo of the rest of the app («Tocá», «Escribí»); accessibility hints describe what a control does, in the
/// third person («Abre la libreta»), as VoiceOver's own hints do.
enum ToolHints {
    #if os(iOS)
    static let text = "Tocá la página para escribir · Markdown y $fórmulas$"
    static let handwriting = "Escribí con el Apple Pencil: tras una pausa, la escritura se convierte en texto."
    #else
    static let text = "Hacé clic en la página para escribir · Markdown y $fórmulas$"
    static let handwriting = "Escribí con el mouse, el trackpad o una tableta: tras una pausa, la escritura se convierte en texto."
    #endif
}
