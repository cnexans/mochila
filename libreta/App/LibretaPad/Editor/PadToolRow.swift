import LibretaCore
import SwiftUI

/// The iPad tool row (docs/mockups/Main): the 11 tools («Mano» first) + «Fórmula» + «Imagen» (Fotos, Archivos, Cámara) as 44 pt
/// targets, then the shared contextual options of the current tool. When the row is wider than the screen (the lasso's
/// options on an 11-inch iPad in landscape, narrow windows) it scrolls sideways, and the hidden side fades out under a
/// chevron button that scrolls there (round 4: «Seleccionar todo» sat past the edge with nothing to say so).
/// The palettes a Pencil double tap asks for («mostrar colores», «mostrar grosor») open from here.
struct PadToolRow: View {
    @Bindable var tools: ToolState
    let editor: EditorModel
    @Bindable var state: PadEditorState
    var paper: PaperColor
    var onFormula: () -> Void
    var onImage: (PadImageSource) -> Void
    var onToolChosen: (EditorTool) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The visible width of the row, and the content's frame in it (x < 0 once scrolled).
    @State private var rowWidth: CGFloat = 0
    @State private var content: CGRect = .zero
    private static let space = "pad.toolRow"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    toolGroup.id(Edge.leading)
                    // «Mano» has no contextual options.
                    if !tools.tool.navigatesOnly {
                        Rectangle().fill(Theme.border).frame(width: 1, height: 28).accessibilityHidden(true)
                        ContextualToolRow(tools: tools, editor: editor, paper: paper)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Color.clear.frame(width: 1, height: 1).id(Edge.trailing).accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 0, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { content = $0 }
            }
            .coordinateSpace(name: Self.space)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
            .overlay(alignment: .trailing) {
                if Self.overflow(content: content, width: rowWidth).trailing {
                    edgeHint(.trailing) { withAnimation { proxy.scrollTo(Edge.trailing, anchor: .trailing) } }
                }
            }
            .overlay(alignment: .leading) {
                if Self.overflow(content: content, width: rowWidth).leading {
                    edgeHint(.leading) { withAnimation { proxy.scrollTo(Edge.leading, anchor: .leading) } }
                }
            }
        }
        .frame(height: 56)
        .popover(isPresented: $state.showColors) {
            PaletteView(tools: tools) { hex in
                tools.setColor(hex)
                state.showColors = false
            }
        }
        .background(alignment: .trailing) {
            Color.clear.frame(width: 1, height: 1)
                .popover(isPresented: $state.showWidth) {
                    VStack(alignment: .leading) {
                        Text("Grosor").font(.headline)
                        Slider(value: Binding(get: { tools.currentWidth }, set: { tools.currentWidth = ($0 * 10).rounded() / 10 }),
                               in: InkGeometry.widthSliderRange)
                            .frame(width: 240)
                            .accessibilityLabel("Grosor")
                        Text(ContextualToolRow.points(tools.currentWidth)).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(16)
                    .accessibilityIdentifier(PadAccessibilityID.widthPopover)
                }
        }
    }

    /// Which sides of the row hide content (more than a point of it).
    static func overflow(content: CGRect, width: CGFloat) -> (leading: Bool, trailing: Bool) {
        guard width > 0, content.width > width + 1 else { return (false, false) }
        return (content.minX < -1, content.maxX > width + 1)
    }

    /// A fade over the hidden side with a chevron that scrolls there.
    private func edgeHint(_ edge: Edge, action: @escaping () -> Void) -> some View {
        let trailing = edge == .trailing
        return HStack(spacing: 0) {
            if trailing {
                LinearGradient(colors: [Theme.chrome.opacity(0), Theme.chrome], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 28)
                    .allowsHitTesting(false)
            }
            Button(action: action) {
                Image(systemName: trailing ? "chevron.right" : "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 32, height: 44)
                    .background(Theme.chrome)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(trailing ? "Más opciones" : "Volver al principio de la barra")
            .accessibilityHint(trailing ? "Desplaza la barra de herramientas hasta el final" : "Desplaza la barra de herramientas al principio")
            .accessibilityIdentifier(trailing ? PadAccessibilityID.toolRowMore : PadAccessibilityID.toolRowBack)
            if !trailing {
                LinearGradient(colors: [Theme.chrome, Theme.chrome.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 28)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 56)
    }

    private var toolGroup: some View {
        HStack(spacing: 2) {
            ForEach(EditorTool.allCases) { tool in
                button(tool.icon, label: tool.accessibilityLabel, id: AccessibilityID.tool(tool.rawValue), selected: tools.tool == tool) {
                    tools.tool = tool
                    onToolChosen(tool)
                }
            }
            button(.formula, label: "Fórmula", id: AccessibilityID.tool("formula"), selected: false, action: onFormula)
            Menu {
                Button { onImage(.photos) } label: { Label("Fotos", systemImage: "photo.on.rectangle") }
                    .accessibilityIdentifier(PadAccessibilityID.imagePhotos)
                Button { onImage(.files) } label: { Label("Archivos", systemImage: "folder") }
                    .accessibilityIdentifier(PadAccessibilityID.imageFiles)
                if PadPlatform.cameraAvailable {
                    Button { onImage(.camera) } label: { Label("Cámara", systemImage: "camera") }
                        .accessibilityIdentifier(PadAccessibilityID.imageCamera)
                }
            } label: {
                IconView(icon: .image, size: 21)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(Theme.primaryText)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Imagen")
            .accessibilityIdentifier(AccessibilityID.tool("image"))
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.segmentBackground))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Herramientas")
    }

    private func button(_ icon: AppIcon, label: String, id: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon: icon, size: 21)
                .frame(width: 44, height: 44)
                .foregroundStyle(selected ? Theme.accent : Theme.primaryText)
                .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Theme.card : .clear)
                    .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
