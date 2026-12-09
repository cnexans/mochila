import LibretaCore
import SwiftUI

/// The iPad tool row (docs/mockups/Main): the 10 tools + «Fórmula» + «Imagen» (Fotos, Archivos, Cámara) as 44 pt
/// targets, then the shared contextual options of the current tool. In narrow windows the row scrolls sideways.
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

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                toolGroup
                Rectangle().fill(Theme.border).frame(width: 1, height: 28).accessibilityHidden(true)
                ContextualToolRow(tools: tools, editor: editor, paper: paper)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 12)
            .frame(minWidth: 0, alignment: .leading)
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
