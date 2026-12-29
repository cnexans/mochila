import LienzoCore
import SwiftUI

extension Path {
    /// `ElementPath` moved to `origin`.
    init(_ path: ElementPath, origin: CGPoint = .zero, scale: CGFloat = 1) {
        self.init()
        func p(_ v: [Double], _ i: Int) -> CGPoint { CGPoint(x: origin.x + v[i] * scale, y: origin.y + v[i + 1] * scale) }
        for c in path.commands {
            switch c.op {
            case "M": move(to: p(c.values, 0))
            case "L": addLine(to: p(c.values, 0))
            case "C": addCurve(to: p(c.values, 4), control1: p(c.values, 0), control2: p(c.values, 2))
            default: closeSubpath()
            }
        }
    }
}

/// Outline of an element.
struct ElementShape: InsettableShape {
    enum Part { case outline, detail }

    let look: ElementLook
    /// Screen points per board unit (the inline editor draws the card at the zoom).
    var scale: CGFloat = 1
    var part = Part.outline
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 0, r.height > 0 else { return Path() }
        let paths = look.paths(width: r.width, height: r.height, scale: scale)
        switch part {
        case .outline: return Path(paths.outline, origin: r.origin)
        case .detail: return paths.detail.map { Path($0, origin: r.origin) } ?? Path()
        }
    }

    func inset(by amount: CGFloat) -> ElementShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

/// Fill and lines of an element, without its text.
struct ElementBackground: View {
    let look: ElementLook
    let color: ItemColor?
    var scale: CGFloat = 1

    static let lineWidth: CGFloat = 1.5

    var body: some View {
        switch look {
        case .text: Color.clear
        case .sticky: ElementShape(look: look, scale: scale).fill(Theme.stickyFill(color))
        default:
            let line = StrokeStyle(lineWidth: Self.lineWidth * scale, lineCap: .round, lineJoin: .round)
            let stroke = Theme.connectionColor(color)
            ZStack {
                ElementShape(look: look, scale: scale).fill(Theme.cardFill(color))
                ElementShape(look: look, scale: scale).strokeBorder(stroke, style: line)
                ElementShape(look: look, scale: scale, part: .detail, insetAmount: line.lineWidth / 2).stroke(stroke, style: line)
            }
        }
    }
}

/// Icon of an element, in a square of `size`.
struct ElementIconView: View {
    let name: String
    let size: CGFloat

    var body: some View {
        if let path = ElementIcon.path(name) {
            let k = size / CGFloat(ElementIcon.box)
            ZStack {
                if let tint = ElementIcon.tint(name) { Path(tint, scale: k).fill().opacity(ElementIcon.tintOpacity) }
                Path(path, scale: k).stroke(style: StrokeStyle(lineWidth: 2 * k, lineCap: .round, lineJoin: .round))
            }
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

extension ElementLook {
    /// Font size of the text at 100 % zoom.
    var fontSize: CGFloat {
        switch self {
        case .sticky: return 15
        case .text: return 18
        default: return Theme.noteFontSize
        }
    }

    /// Space around the text inside `textArea`.
    var textPadding: CGFloat {
        switch self {
        case .sticky: return 16
        case .text: return 4
        default: return Theme.cardPadding
        }
    }

    static let iconSize: CGFloat = 32
}

/// Puts the text in the part of the box that the outline leaves free (`textArea`), centered for shapes, and makes the
/// box as tall as the text needs, at least `minHeight`.
struct ElementTextLayout: Layout {
    let look: ElementLook
    let minHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 200
        let area = look.textArea
        let content = subviews.first?.sizeThatFits(ProposedViewSize(width: width * area.w, height: nil)).height ?? 0
        return CGSize(width: width, height: max(minHeight, (content / area.h).rounded(.up)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let proposal = ProposedViewSize(width: bounds.width * look.textArea.w, height: nil)
        // The lid of a cylinder and of a queue push the text away from it.
        let dx: CGFloat = look == .queue ? -bounds.width * 0.04 : 0
        let dy: CGFloat = look == .cylinder ? bounds.height * 0.09 : 0
        if look.isShape {
            subviews.first?.place(at: CGPoint(x: bounds.midX + dx, y: bounds.midY + dy), anchor: .center, proposal: proposal)
        } else {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
        }
    }
}

/// Miniature of a catalogue entry for the panel and menus.
struct ElementGlyph: View {
    let preset: ElementPreset

    var body: some View {
        Group {
            if let icon = preset.icon {
                ElementIconView(name: icon, size: 30)
            } else if let look = preset.look {
                switch look {
                case .text: Text("T").font(.system(size: 22, weight: .medium, design: .serif))
                case .sticky: ElementBackground(look: look, color: nil).frame(width: 26, height: 26)
                default:
                    let scale: CGFloat = 0.35
                    ZStack {
                        ElementShape(look: look, scale: scale).stroke(lineWidth: 1.5)
                        ElementShape(look: look, scale: scale, part: .detail).stroke(lineWidth: 1.5)
                    }
                    .frame(width: look == .cylinder ? 24 : 38, height: 26)
                }
            } else {
                Image(systemName: "note.text").font(.system(size: 20))
            }
        }
        .frame(width: 42, height: 30)
    }
}

/// «Elementos»: everything that can be put on the board, by group, with a search field.
struct ElementsPanel: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""

    var body: some View {
        let found = ElementPreset.search(query)
        VStack(spacing: 0) {
            TextField("Buscar elementos", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = found.first, !query.isEmpty { insert(first) } }
                .accessibilityIdentifier(AccessibilityID.elementsSearch)
                .padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(ElementPreset.groups, id: \.id) { group in
                        let entries = found.filter { $0.group == group.id }
                        if !entries.isEmpty {
                            Text(group.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 6)], spacing: 6) {
                                ForEach(entries) { tile($0) }
                            }
                        }
                    }
                    if found.isEmpty {
                        Text("Ningún elemento coincide").foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity).padding(.top, 30)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 370, height: 480)
        .accessibilityIdentifier(AccessibilityID.elementsPanel)
    }

    private func insert(_ preset: ElementPreset) {
        app.showsElements = false
        app.createElement(preset)
    }

    private func tile(_ preset: ElementPreset) -> some View {
        Button { insert(preset) } label: {
            VStack(spacing: 4) {
                ElementGlyph(preset: preset)
                Text(preset.title).font(.system(size: 11)).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.title)
        .accessibilityIdentifier(AccessibilityID.element(preset.id))
    }
}

/// Toolbar button that opens `ElementsPanel`.
struct ElementsToolbarButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Button { app.showsElements.toggle() } label: { Label("Elementos", systemImage: "square.on.circle") }
            .help("Notas adhesivas, formas y piezas de sistemas (⇧⌘E)")
            .accessibilityIdentifier(AccessibilityID.toolbarElements)
            .popover(isPresented: $app.showsElements) { ElementsPanel().environment(app) }
    }
}

/// «Convertir en» of the context menu of a note.
struct ElementConvertMenu: View {
    let app: AppModel
    let item: Item

    var body: some View {
        Menu("Convertir en") {
            ForEach(ElementPreset.groups, id: \.id) { group in
                Menu(group.title) {
                    ForEach(ElementPreset.all.filter { $0.group == group.id }) { preset in
                        Button {
                            app.convert(app.targetIds(for: item.id), to: preset)
                        } label: {
                            if item.element == preset { Label(preset.title, systemImage: "checkmark") } else { Text(preset.title) }
                        }
                    }
                }
            }
        }
    }
}
