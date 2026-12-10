import LibretaCore
import UIKit
import UniformTypeIdentifiers

/// A hardware-keyboard shortcut of the canvas (docs/SPEC.md "Mac shortcuts … iPad: same with hardware keyboard").
/// Pure data so the logic tests can drive `PadCanvasView.perform(_:)` without UIKit's key events.
enum CanvasKey: Equatable {
    case tool(EditorTool)
    case undo, redo, copy, cut, paste, duplicate, selectAll, delete, escape
    case nudge(dx: Double, dy: Double)
    case previousPage, nextPage
    case zoomIn, zoomOut, actualSize, fitWidth
    case search, addPage, toggleThumbnails, back
}

extension PadCanvasView {
    // MARK: Hardware keyboard

    /// The canvas's key commands (shown in the ⌘ overlay with Spanish titles).
    var canvasKeyCommands: [UIKeyCommand] {
        // While a text box is typed in, every key (letters, ⌫, arrows, ⌘Z) belongs to the text view.
        guard textEditor == nil else { return [] }
        var list: [UIKeyCommand] = []
        func add(_ input: String, _ flags: UIKeyModifierFlags = [], _ title: String?, priority: Bool = false) {
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(handleKeyCommand(_:)))
            if let title { c.discoverabilityTitle = title } else { c.attributes = .hidden }
            c.wantsPriorityOverSystemBehavior = priority
            list.append(c)
        }
        for tool in EditorTool.allCases {
            if let s = tool.shortcut { add(String(s), [], tool.displayName) }
        }
        add("z", .command, "Deshacer")
        add("z", [.command, .shift], "Rehacer")
        add("c", .command, "Copiar")
        add("x", .command, "Cortar")
        add("v", .command, "Pegar")
        add("d", .command, "Duplicar")
        add("a", .command, "Seleccionar todo")
        add("\u{8}", [], "Eliminar la selección", priority: true)
        add(UIKeyCommand.inputDelete, [], nil, priority: true)
        add(UIKeyCommand.inputEscape, [], "Deseleccionar", priority: true)
        for (input, title) in [(UIKeyCommand.inputLeftArrow, "Izquierda"), (UIKeyCommand.inputRightArrow, "Derecha"),
                               (UIKeyCommand.inputUpArrow, "Arriba"), (UIKeyCommand.inputDownArrow, "Abajo")] {
            add(input, [], nil, priority: true)
            add(input, .shift, nil, priority: true)
            _ = title
        }
        add(UIKeyCommand.inputUpArrow, .command, "Página anterior", priority: true)
        add(UIKeyCommand.inputDownArrow, .command, "Página siguiente", priority: true)
        add("+", .command, "Acercar")
        add("=", .command, nil)
        add("-", .command, "Alejar")
        add("0", .command, "Tamaño real")
        add("9", .command, "Ajustar al ancho")
        add("f", .command, "Buscar en la libreta")
        add("n", [.command, .alternate], "Añadir página")
        add("t", [.command, .alternate], "Mostrar u ocultar miniaturas")
        add("[", .command, "Volver a la biblioteca")
        return list
    }

    /// Key command → shortcut.
    static func key(input: String?, modifiers: UIKeyModifierFlags) -> CanvasKey? {
        guard let input else { return nil }
        let flags = modifiers.intersection([.command, .shift, .alternate, .control])
        let step = flags.contains(.shift) ? 10.0 : 1.0
        switch (input, flags) {
        case ("z", [.command]): return .undo
        case ("z", [.command, .shift]), ("Z", [.command, .shift]): return .redo
        case ("c", [.command]): return .copy
        case ("x", [.command]): return .cut
        case ("v", [.command]): return .paste
        case ("d", [.command]): return .duplicate
        case ("a", [.command]): return .selectAll
        case ("\u{8}", []), (UIKeyCommand.inputDelete, []): return .delete
        case (UIKeyCommand.inputEscape, []): return .escape
        case (UIKeyCommand.inputUpArrow, [.command]): return .previousPage
        case (UIKeyCommand.inputDownArrow, [.command]): return .nextPage
        case (UIKeyCommand.inputLeftArrow, []), (UIKeyCommand.inputLeftArrow, [.shift]): return .nudge(dx: -step, dy: 0)
        case (UIKeyCommand.inputRightArrow, []), (UIKeyCommand.inputRightArrow, [.shift]): return .nudge(dx: step, dy: 0)
        case (UIKeyCommand.inputUpArrow, []), (UIKeyCommand.inputUpArrow, [.shift]): return .nudge(dx: 0, dy: -step)
        case (UIKeyCommand.inputDownArrow, []), (UIKeyCommand.inputDownArrow, [.shift]): return .nudge(dx: 0, dy: step)
        case ("+", [.command]), ("=", [.command]), ("+", [.command, .shift]): return .zoomIn
        case ("-", [.command]): return .zoomOut
        case ("0", [.command]): return .actualSize
        case ("9", [.command]): return .fitWidth
        case ("f", [.command]): return .search
        case ("n", [.command, .alternate]): return .addPage
        case ("t", [.command, .alternate]): return .toggleThumbnails
        case ("[", [.command]): return .back
        default:
            if flags.isEmpty || flags == .shift, input.count == 1, let tool = EditorTool.forShortcut(input.first!) { return .tool(tool) }
            return nil
        }
    }

    @objc func handleKeyCommand(_ command: UIKeyCommand) {
        guard let key = Self.key(input: command.input, modifiers: command.modifierFlags) else { return }
        perform(key)
    }

    /// Runs a shortcut. Arrows nudge the selection (⇧: 10 pt) or, with nothing selected, change page.
    func perform(_ key: CanvasKey) {
        switch key {
        case .tool(let t):
            model.tools.tool = t
            toolChanged()
        case .undo: model.undo()
        case .redo: model.redo()
        case .copy: copySelection()
        case .cut: cutSelection()
        case .paste: paste()
        case .duplicate: model.duplicateSelection()
        case .selectAll: model.selectAll()
        case .delete: model.deleteSelection()
        case .escape:
            if model.selection != nil { model.clearSelection() } else { state.searchShown = false }
        case .nudge(let dx, let dy):
            if model.selection != nil {
                model.nudgeSelection(dx: dx, dy: dy)
            } else if dx < 0 {
                model.goToPage(model.currentPageIndex - 1)
            } else if dx > 0 {
                model.goToPage(model.currentPageIndex + 1)
            }
        case .previousPage: model.goToPage(model.currentPageIndex - 1)
        case .nextPage: model.goToPage(model.currentPageIndex + 1)
        case .zoomIn: zoomIn()
        case .zoomOut: zoomOut()
        case .actualSize: actualSize()
        case .fitWidth: fitWidth()
        case .search: state.searchShown = true
        case .addPage: state.addPageShown = true
        case .toggleThumbnails: model.thumbnailsVisible.toggle()
        case .back: app.closeEditor()
        }
    }

    func canPerform(_ action: Selector) -> Bool {
        switch action {
        case #selector(UIResponderStandardEditActions.copy(_:)), #selector(UIResponderStandardEditActions.cut(_:)),
             #selector(UIResponderStandardEditActions.delete(_:)):
            return model.selection != nil
        case #selector(UIResponderStandardEditActions.paste(_:)):
            return (app.platform as? PadPlatform)?.pasteboardHasContents ?? false
        case #selector(UIResponderStandardEditActions.selectAll(_:)):
            return true
        default:
            return false
        }
    }

    // MARK: Pasteboard

    func copySelection() {
        guard let data = model.copySelectionData() else { return }
        app.platform?.writePasteboard(elements: data, png: model.selectionPNG(), text: nil)
    }

    func cutSelection() {
        let png = model.selectionPNG()
        guard let data = model.cutSelection() else { return }
        app.platform?.writePasteboard(elements: data, png: png, text: nil)
    }

    /// Pastes in-app elements, an image or text onto the current page (or at `point` of page `index`).
    func paste(pageIndex index: Int? = nil, at point: Point? = nil) {
        guard let contents = app.platform?.readPasteboard() else { return }
        let i = index ?? model.currentPageIndex
        guard model.pages.indices.contains(i) else { return }
        let pageId = model.pages[i].id
        let center = point ?? visibleCenter(on: i)
        switch contents {
        case .elements(let data): model.paste(elementsData: data, pageId: pageId)
        case .image(let data): model.insertImage(data: data, pageId: pageId, center: center)
        case .text(let s):
            guard let page = model.page(pageId) else { return }
            let c = center ?? Point(page.paper.width / 2, page.paper.height / 3)
            model.beginNewText(pageId: pageId, at: Point(c.x - 120, c.y), markdown: s)
            model.commitText()
        }
    }

    // MARK: Long press (edit menu, Pencil-only mode)

    @objc func handleLongPress(_ r: UILongPressGestureRecognizer) {
        guard r.state == .began, let editMenu else { return }
        // A palm resting while the Pencil writes is not a long press.
        guard !palm.pencilBusy(at: ProcessInfo.processInfo.systemUptime) else { return }
        let doc = r.location(in: documentView)
        guard let i = pageIndex(at: doc) else { return }
        let p = pagePoint(doc, i)
        let pageId = model.pages[i].id
        if model.selection?.pageId != pageId || !(model.selection?.geometry.box.contains(p) ?? false) {
            if model.tapSelect(pageId: pageId, at: p, tolerance: 10 / magnification, includeStrokes: true) == nil {
                model.clearSelection()
            }
        }
        menuPoint = (i, p)
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: r.location(in: scrollView)))
    }

    // MARK: Hover (Apple Pencil hover, trackpad pointer)

    @objc func handleHover(_ r: UIHoverGestureRecognizer) {
        switch r.state {
        case .began, .changed:
            let doc = r.location(in: documentView)
            guard let i = pageIndex(at: doc), let pv = pageView(at: i), !inputActive else { clearHover(); return }
            for v in pageViews.values where v !== pv { v.setCursor(center: nil, radius: 0) }
            let p = pagePoint(doc, i)
            let pencil = r.zOffset > 0
            let tools = model.tools
            let paper = model.pages[i].paper.color
            if tools.tool == .eraser {
                pv.setCursor(center: p, radius: tools.eraserSize.radius)
            } else if tools.tool.drawsInk, let style = tools.strokeStyle(paper: paper) {
                let color = CGDisplayListRenderer.cgColor(RGBAColor(hex: style.color) ?? .black)
                pv.setCursor(center: p, radius: max(style.width / 2, 1.5 / magnification), fill: color.copy(alpha: 0.35) ?? color)
            } else {
                pv.setCursor(center: nil, radius: 0)
            }
            if pencil, tools.tool.drawsInk || tools.tool == .eraser {
                let detail = tools.tool == .eraser ? tools.eraserSize.displayName.lowercased()
                    : ContextualToolRow.points(tools.currentWidth).replacingOccurrences(of: " pt", with: "")
                let label = "Pencil en hover · \(tools.tool.displayName.lowercased()) \(detail)"
                let loc = r.location(in: self)
                state.hover = PadEditorState.HoverInfo(location: CGPoint(x: loc.x, y: loc.y), label: label)
            } else {
                state.hover = nil
            }
        default:
            clearHover()
        }
    }

    func clearHover() {
        if state.hover != nil { state.hover = nil }
        guard !inputActive else { return }
        for v in pageViews.values where v.cursorShown { v.setCursor(center: nil, radius: 0) }
    }

    /// Pencil double tap / squeeze: tool switch now, palettes through the SwiftUI editor.
    func runPencilAction(_ action: PencilAction, at location: CGPoint?) {
        if action.apply(to: model.tools) { toolChanged(); return }
        switch action {
        case .showColors: state.showColors = true
        case .showInkAttributes: state.showWidth = true
        case .showToolPalette:
            state.paletteAnchor = location
            state.showToolPalette = true
        default: break
        }
    }
}

// MARK: - Edit menu

extension PadCanvasView: UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let (i, p) = menuPoint, model.pages.indices.contains(i) else { return nil }
        let pageId = model.pages[i].id
        var items: [UIMenuElement] = []
        if model.selection != nil {
            items.append(UIAction(title: "Copiar") { [weak self] _ in self?.copySelection() })
            items.append(UIAction(title: "Cortar") { [weak self] _ in self?.cutSelection() })
            items.append(UIAction(title: "Duplicar") { [weak self] _ in self?.model.duplicateSelection() })
            if model.selectionHasHandwriting {
                items.append(UIAction(title: "Convertir a texto") { [weak self] _ in self?.model.convertSelectionToText() })
            }
            items.append(UIAction(title: "Eliminar", attributes: .destructive) { [weak self] _ in self?.model.deleteSelection() })
            if let error = model.selectionTextNotice {
                // The box shows the formula's TeX source: the menu says what is wrong with it.
                items.append(UIAction(title: error, attributes: .disabled) { _ in })
            }
        }
        if (app.platform as? PadPlatform)?.pasteboardHasContents == true {
            items.append(UIAction(title: "Pegar") { [weak self] _ in self?.paste(pageIndex: i, at: p) })
        }
        items.append(UIAction(title: "Seleccionar todo") { [weak self] _ in self?.model.selectAll(pageId: pageId) })
        items.append(UIAction(title: "Nuevo texto aquí") { [weak self] _ in
            guard let self else { return }
            self.model.beginNewText(pageId: pageId, at: p)
            self.showTextEditor()
        })
        return UIMenu(children: items)
    }
}

// MARK: - Apple Pencil double tap / squeeze

extension PadCanvasView: UIPencilInteractionDelegate {
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        runPencilAction(PencilAction.from(UIPencilInteraction.preferredTapAction), at: nil)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        runPencilAction(PencilAction.from(UIPencilInteraction.preferredTapAction), at: tap.hoverPose.map { $0.location })
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        runPencilAction(PencilAction.from(UIPencilInteraction.preferredSqueezeAction), at: squeeze.hoverPose.map { $0.location })
    }
}

// MARK: - Drag & drop (images, PDFs, .libreta, Libreta elements)

extension PadCanvasView: UIDropInteractionDelegate {
    static let droppableTypes: [UTType] = [UTType(Lasso.pasteboardType) ?? .data, .pdf, FileKind.libretaType, .image]

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: Self.droppableTypes.map(\.identifier))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        let doc = session.location(in: documentView)
        let i = pageIndex(at: doc) ?? model.currentPageIndex
        guard model.pages.indices.contains(i) else { return }
        let point = pageIndex(at: doc) != nil ? pagePoint(doc, i) : visibleCenter(on: i)
        let pageId = model.pages[i].id
        for item in session.items {
            let provider = item.itemProvider
            if provider.hasItemConformingToTypeIdentifier(Lasso.pasteboardType) {
                load(provider, type: Lasso.pasteboardType) { [weak self] data in self?.model.paste(elementsData: data, pageId: pageId) }
            } else if provider.hasItemConformingToTypeIdentifier(FileKind.libretaType.identifier) {
                loadFile(provider, type: FileKind.libretaType.identifier) { [weak self] url in self?.app.open(urls: [url]) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                load(provider, type: UTType.pdf.identifier) { [weak self] data in self?.model.insertPDF(data: data, atEnd: false) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                load(provider, type: UTType.image.identifier) { [weak self] data in
                    self?.model.insertImage(data: data, pageId: pageId, center: point)
                    self?.model.tools.tool = .lasso
                }
            }
        }
    }

    private func load(_ provider: NSItemProvider, type: String, _ done: @escaping @MainActor (Data) -> Void) {
        provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            guard let data else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(data) } }
        }
    }

    private func loadFile(_ provider: NSItemProvider, type: String, _ done: @escaping @MainActor (URL) -> Void) {
        provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
            guard let url else { return }
            // The file is deleted when this returns: keep a copy.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)-\(url.lastPathComponent)")
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(copy) } }
        }
    }
}
