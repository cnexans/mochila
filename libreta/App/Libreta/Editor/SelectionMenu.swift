import AppKit
import LibretaCore
import SwiftUI

/// The floating menu over a lasso selection (docs/mockups/MacPdf): Color, Grosor, Copiar, Cortar, Duplicar,
/// Convertir a texto, Captura, Eliminar — plus Recortar / Girar for an image and Editar for a text box.
struct SelectionMenuView: View {
    let model: EditorModel
    let app: AppModel
    weak var host: CanvasHostView?
    @State private var colorShown = false
    @State private var widthShown = false
    @State private var width = 2.0

    private var single: Element? {
        let els = model.selectedElements
        return els.count == 1 ? els.first : nil
    }

    private var hasStrokes: Bool { model.selectedElements.contains { $0.kind == .stroke } }

    var body: some View {
        HStack(spacing: 2) {
            item("Color", id: "color") { colorShown = true }
                .popover(isPresented: $colorShown) {
                    PaletteView(tools: model.tools) { hex in model.recolorSelection(hex); colorShown = false }
                }
            if hasStrokes {
                item("Grosor", id: "width") {
                    width = model.selectedElements.compactMap { e -> Double? in
                        if case .stroke(let s, _) = e.content { return s.width } else { return nil }
                    }.first ?? 2
                    widthShown = true
                }
                .popover(isPresented: $widthShown) {
                    VStack(alignment: .leading) {
                        Text("Grosor").font(.headline)
                        Slider(value: $width, in: InkGeometry.widthSliderRange) { editing in
                            if !editing { model.rewidthSelection((width * 10).rounded() / 10) }
                        }
                        .frame(width: 220)
                        .accessibilityLabel("Grosor")
                        Text(ContextualToolRow.points(width)).font(.caption)
                    }
                    .padding(16)
                }
            }
            item("Copiar", id: "copy") { host?.documentView.copy(nil) }
            item("Cortar", id: "cut") { host?.documentView.cut(nil) }
            item("Duplicar", id: "duplicate") { model.duplicateSelection() }
            if let e = single, case .text = e.content {
                item("Editar", id: "editText") {
                    if let i = model.pageIndex(e.pageId) {
                        model.beginEditing(textId: e.id, pageId: model.pages[i].id)
                        host?.documentView.showTextEditor()
                    }
                }
            }
            if let e = single, case .image = e.content {
                item("Recortar…", id: "crop") { model.cropTarget = CropTarget(pageId: e.pageId, elementId: e.id) }
                item("Girar", id: "rotate") { model.rotateSelection(degrees: 90) }
            }
            if model.selectionHasHandwriting {
                item("Convertir a texto", id: "convert", color: Theme.accent, bold: true) { model.convertSelectionToText() }
            }
            item("Captura", id: "capture") {
                if let png = model.selectionPNG() {
                    app.platform?.writePasteboard(elements: nil, png: png, text: nil)
                    model.message = .notice("Captura copiada como imagen")
                }
            }
            item("Eliminar", id: "delete", color: Theme.danger) { model.deleteSelection() }
        }
        .padding(4)
        .overlay(alignment: .bottomLeading) { mathError }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card).shadow(color: .black.opacity(0.18), radius: 10, y: 6))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selección")
    }

    /// The selected box's TeX error, under the menu (the box shows the formula's source instead).
    @ViewBuilder private var mathError: some View {
        if let error = model.selectionTextNotice {
            Text(error)
                .font(.caption)
                .foregroundStyle(Theme.danger)
                .lineLimit(3)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.card).shadow(color: .black.opacity(0.12), radius: 4, y: 2))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420, alignment: .leading)
                .offset(y: 40)
                .accessibilityIdentifier("selection.mathError")
                .help(error)
        }
    }

    private func item(_ title: String, id: String, color: Color? = nil, bold: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: bold ? .semibold : .medium))
                .foregroundStyle(color ?? Theme.primaryText)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(AccessibilityID.selectionAction(id))
    }
}

/// Right-click menus of the canvas.
@MainActor
enum CanvasMenus {
    static func contextMenu(for canvas: CanvasDocumentView, pageIndex: Int, point: Point) -> NSMenu {
        let model = canvas.model
        let menu = NSMenu()
        let pageId = model.pages[pageIndex].id
        func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if model.selection != nil {
            add("Copiar") { canvas.copy(nil) }
            add("Cortar") { canvas.cut(nil) }
            add("Duplicar") { model.duplicateSelection() }
            if model.selectionHasHandwriting { add("Convertir a texto") { model.convertSelectionToText() } }
            add("Eliminar") { model.deleteSelection() }
            menu.addItem(.separator())
        }
        add("Pegar", enabled: canvas.app.platform?.readPasteboard() != nil) { canvas.paste(nil) }
        add("Seleccionar todo") { model.selectAll(pageId: pageId) }
        add("Nuevo texto aquí") {
            model.beginNewText(pageId: pageId, at: point)
            canvas.showTextEditor()
        }
        menu.addItem(.separator())
        add("Añadir página después") { model.addPage(after: pageId) }
        add("Duplicar página") { model.duplicatePage(pageId) }
        let bookmarked = model.page(pageId)?.bookmarked ?? false
        add(bookmarked ? "Quitar marcador" : "Añadir marcador") { model.toggleBookmark(pageId) }
        add("Cambiar papel…") { model.paperSheetPageId = pageId }
        add("Eliminar página", enabled: model.pages.count > 1) { model.deletePages([pageId]) }
        return menu
    }
}

/// NSMenuItem running a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}
