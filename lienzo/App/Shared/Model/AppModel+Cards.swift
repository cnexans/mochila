import Foundation
import LienzoCore
import UniformTypeIdentifiers

/// Card creation, editing and card-level commands (toolbar, menus, context menu, keyboard).
extension AppModel {
    var hasBoard: Bool { navigation.currentBoardId != nil && document.board != nil }

    // MARK: - Creation

    /// Top-left position for a new card of `size` (toolbar, ⌘N, palette, paste and pickers without a
    /// point): centered in the visible canvas when that spot is free, else the free spot nearest to it.
    /// SPEC "Auto placement": never overlap existing cards (30 pt padding). Occupied space = the cards
    /// as displayed (measured heights, columns with their children) plus placeholders of inserts still
    /// loading. Only a double tap / "Nueva nota aquí" places a card at an explicit point.
    func creationOrigin(size: CGSize) -> CGPoint {
        let layout = document.layout
        var occupied = layout.frames.compactMap { id, _ in layout.columnOf[id] == nil ? displayFrame(id) : nil }
        let boardId = navigation.currentBoardId
        occupied += canvas.pendingCards.filter { $0.boardId == boardId }.map(\.frame)
        return Self.freeOrigin(size: size, around: canvas.visibleCenter, occupied: occupied)
    }

    /// Spacing of the candidate positions `freeOrigin` tries around the center.
    nonisolated static let freeOriginStep: CGFloat = 20
    /// Rings of candidates tried before giving up and going below the content (2400 pt around).
    nonisolated static let freeOriginRings = 120

    /// Top-left of a `size` card centered on `center` if it keeps `padding` from every `occupied`
    /// frame; otherwise the nearest free position on a `freeOriginStep` grid around it (rings of
    /// growing distance, nearest candidate of the first ring that has one). When nothing near is
    /// free, the card goes below everything, centered horizontally.
    nonisolated static func freeOrigin(size: CGSize, around center: CGPoint, occupied: [CGRect],
                                       padding: CGFloat = CGFloat(Geometry.padding)) -> CGPoint {
        let start = CGPoint(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded())
        let step = freeOriginStep, rings = freeOriginRings
        // Only frames that a candidate can reach matter (big boards: hundreds of cards).
        let reach = CGRect(origin: start, size: size)
            .insetBy(dx: -(CGFloat(rings) * step + padding), dy: -(CGFloat(rings) * step + padding))
        let nearby = occupied.filter { $0.intersects(reach) }
        func isFree(_ origin: CGPoint) -> Bool {
            let padded = CGRect(origin: origin, size: size).insetBy(dx: -padding, dy: -padding)
            return !nearby.contains { $0.intersects(padded) }
        }
        if isFree(start) { return start }
        for ring in 1...rings {
            var best: (origin: CGPoint, distance: CGFloat)?
            for dy in -ring...ring {
                // The ring's top and bottom rows in full; the rows between only at its two ends.
                let dxs: [Int] = abs(dy) == ring ? Array(-ring...ring) : [-ring, ring]
                for dx in dxs {
                    let candidate = CGPoint(x: start.x + CGFloat(dx) * step, y: start.y + CGFloat(dy) * step)
                    let distance = CGFloat((Double(dx * dx + dy * dy)).squareRoot())
                    if let best, best.distance <= distance { continue }
                    if isFree(candidate) { best = (candidate, distance) }
                }
            }
            if let best { return best.origin }
        }
        let bottom = occupied.map(\.maxY).max() ?? start.y
        return CGPoint(x: start.x, y: (bottom + padding + CGFloat(Geometry.gridGap)).rounded())
    }

    /// Size of the card a prepared insert becomes (core estimates; images keep the asset's aspect).
    static func creationSize(of entry: PreparedInsert) -> CGSize {
        let width = entry.kindForSizing.defaultWidth
        let height: Double
        switch entry {
        case .image(let asset):
            if let w = asset.width, let h = asset.height, w > 0 { height = width * Double(h) / Double(w) } else { height = width * 0.75 }
        case .note(let text):
            height = Item(boardId: "", kind: .note, content: ItemContent(text: text)).estimatedHeight
        case .link(let url, _):
            height = Self.linkCreationHeight(url: url)
        case .ref, .archive:
            height = Item(boardId: "", kind: .ref).estimatedHeight
        }
        return CGSize(width: width, height: height)
    }

    /// Creates an empty note and starts editing it. `worldPoint` = double-clicked point (the note's
    /// top-left lands just above-left of it); nil = center of the canvas.
    func createNote(at worldPoint: CGPoint? = nil) {
        guard let boardId = navigation.currentBoardId else { return }
        commitEditing()
        commitLabelEditing()
        let width = ItemKind.note.defaultWidth
        let origin = worldPoint.map { CGPoint(x: ($0.x - 24).rounded(), y: ($0.y - 20).rounded()) }
            ?? creationOrigin(size: CGSize(width: width, height: 60))
        guard let result = perform("Nueva nota", { w in
            try w.addNote(to: boardId, text: "", placement: .at(x: Double(origin.x), y: Double(origin.y)))
        }) else { return }
        canvas.select(result.value.id)
        startEditing(result.value.id, creationBatchId: result.batch?.id)
    }

    /// Creates a note with `text` at the center of the canvas and selects it (quick palette).
    func createNote(text: String) {
        guard let boardId = navigation.currentBoardId else { return }
        commitEditing()
        let origin = creationOrigin(size: Self.creationSize(of: .note(text)))
        guard let result = perform("Nueva nota", { w in
            try w.addNote(to: boardId, text: text, placement: .at(x: Double(origin.x), y: Double(origin.y)))
        }) else { return }
        canvas.select(result.value.id)
    }

    /// Adds an element of the catalogue at the center of the canvas (or below `sibling`, with its color) and starts
    /// editing its text. System pieces start with their name, selected so that typing replaces it.
    func createElement(_ preset: ElementPreset, below sibling: Item? = nil) {
        guard let boardId = navigation.currentBoardId else { return }
        guard preset.look != nil else { return createNote() }
        commitEditing()
        commitLabelEditing()
        let text = preset.icon == nil && preset.id != "queue" ? "" : preset.title
        var new = NewItem.element(preset, text: text, color: sibling?.color)
        if let sibling {
            new.w = sibling.w
            new.h = sibling.h
            new.placement = .near(itemId: sibling.id, direction: .below)
        } else {
            let height = Item(boardId: "", kind: .note, w: preset.width, content: preset.content(text: text)).estimatedHeight
            let origin = creationOrigin(size: CGSize(width: preset.width, height: height))
            new.placement = .at(x: Double(origin.x), y: Double(origin.y))
        }
        guard let result = perform("Añadir \(preset.title.lowercased())", { [new] w in try w.addItem(to: boardId, new) }) else { return }
        canvas.select(result.value.id)
        // An empty text cannot be seen, so it goes away like an empty note; an empty shape stays.
        startEditing(result.value.id, creationBatchId: preset.look == .text ? result.batch?.id : nil)
        canvas.editing?.selectsAll = !text.isEmpty
    }

    /// «Convertir en»: turns the notes among `ids` into an element.
    func convert(_ ids: [String], to preset: ElementPreset) {
        commitEditing()
        let notes = ids.filter { document.item($0).map { $0.kind == .note && $0.element != preset } ?? false }
        guard !notes.isEmpty else { return }
        perform("Convertir en \(preset.title.lowercased())") { w in
            for id in notes { var patch = ItemPatch(); patch.element = preset; try w.editItem(id, patch) }
        }
    }

    /// Creates a column titled "Columna" and starts editing its title.
    func createColumn() {
        guard let boardId = navigation.currentBoardId else { return }
        commitEditing()
        let origin = creationOrigin(size: CGSize(width: ItemKind.column.defaultWidth, height: CanvasLayout.minColumnHeight))
        guard let result = perform("Nueva columna", { w in
            try w.addColumn(to: boardId, title: "Columna", placement: .at(x: Double(origin.x), y: Double(origin.y)))
        }) else { return }
        canvas.select(result.value.id)
        startEditing(result.value.id)
    }

    /// Creates a child board of the current board (its card appears on the canvas) and starts
    /// editing the card title.
    func createChildBoardCard(title requested: String? = nil) {
        guard let boardId = navigation.currentBoardId else { return }
        commitEditing()
        let title = uniqueBoardTitle(requested ?? "Nuevo tablero", parentId: boardId)
        let origin = creationOrigin(size: CGSize(width: ItemKind.board.defaultWidth, height: 140))
        guard let result = perform("Nuevo sub-tablero", { w in
            try w.createBoard(title: title, parentId: boardId, placement: .at(x: Double(origin.x), y: Double(origin.y)))
        }) else { return }
        if let card = result.value.card {
            canvas.select(card.id)
            if requested == nil { startEditing(card.id) }
        }
    }

    /// Height reserved when a link or video card is placed: a link's preview image arrives after the
    /// card is written, so room for it is kept (core estimate with an image).
    nonisolated static func linkCreationHeight(url: String) -> Double {
        let kind: ItemKind = YouTube.videoId(from: url) != nil ? .video : .link
        return Item(boardId: "", kind: kind, content: ItemContent(url: url, imageURL: kind == .link ? url : nil)).estimatedHeight
    }

    /// Adds a link (or YouTube video) card at once ("Enlace" / "Video" sheet, ⌘K palette) and starts
    /// fetching its preview, which lands in the same batch. Returns false when the URL is invalid (the
    /// sheet stays open).
    @discardableResult
    func createLink(from raw: String, kind: URLPromptKind) -> Bool {
        guard let url = URLTools.normalize(raw) else {
            show("La URL no es válida", style: .error)
            return false
        }
        if kind == .video, YouTube.videoId(from: url) == nil {
            show("No es un enlace de YouTube", style: .error)
            return false
        }
        guard let boardId = navigation.currentBoardId else { return false }
        commitEditing()
        commitLabelEditing()
        let isVideo = YouTube.videoId(from: url) != nil
        let width = isVideo ? ItemKind.video.defaultWidth : ItemKind.link.defaultWidth
        let origin = creationOrigin(size: CGSize(width: width, height: Self.linkCreationHeight(url: url)))
        guard let result = perform(isVideo ? "Añadir video" : "Añadir enlace", { w in
            try w.addLink(to: boardId, url: url, placement: .at(x: Double(origin.x), y: Double(origin.y)))
        }) else { return false }
        canvas.select(result.value.id)
        startLinkPreviews(for: [result.value], continuing: result.batch?.id)
        return true
    }

    /// Imports image files as assets and adds one image card per file in a single batch (the first
    /// at `worldPoint` or the canvas center, the others to its right without overlapping).
    /// Files are read and hashed off the main thread.
    func addImages(fileURLs: [URL], at worldPoint: CGPoint?) async {
        guard let boardId = navigation.currentBoardId, !fileURLs.isEmpty else { return }
        var assets: [Asset] = []
        let store = store
        for url in fileURLs {
            do { assets.append(try await Self.background { try store.importAsset(fileURL: url, requireImage: true) }) } catch { report(error) }
        }
        guard !assets.isEmpty else { return }
        guard library.entry(boardId) != nil else {
            show("El tablero ya no existe", style: .error)
            return
        }
        let origin = worldPoint ?? creationOrigin(size: Self.creationSize(of: .image(assets[0])))
        let title = assets.count == 1 ? "Añadir imagen" : "Añadir \(assets.count) imágenes"
        guard let result = perform(title, { w -> [Item] in
            var created: [Item] = []
            for asset in assets {
                let placement: Placement = created.last.map { .near(itemId: $0.id, direction: .right) }
                    ?? .at(x: Double(origin.x), y: Double(origin.y))
                created.append(try w.addImage(to: boardId, assetId: asset.id, placement: placement))
            }
            return created
        }) else { return }
        canvas.setSelection(result.value.map(\.id))
    }

    /// "Conectar": connects the selected cards in selection order (a → b → c).
    func connectSelection() {
        commitEditing()
        let ids = canvas.selectionOrder.filter { document.item($0) != nil }
        guard ids.count >= 2 else {
            show("Selecciona dos o más tarjetas, o arrastra el punto del borde derecho de una tarjeta hasta otra")
            return
        }
        perform(ids.count == 2 ? "Conectar tarjetas" : "Conectar \(ids.count) tarjetas") { w in
            for (from, to) in zip(ids, ids.dropFirst()) { try w.connect(from: from, to: to) }
        }
    }

    /// Unique child title ("Nuevo tablero", "Nuevo tablero 2", …) among the siblings.
    func uniqueBoardTitle(_ base: String, parentId: String?) -> String {
        let siblings = Set(library.boardList.filter { $0.board.parentId == parentId }.map { $0.board.title.lowercased() })
        guard siblings.contains(base.lowercased()) else { return base }
        var n = 2
        while siblings.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: - Commands on cards

    /// Ids a context-menu command applies to: the whole selection when the card is selected.
    func targetIds(for id: String) -> [String] {
        canvas.isSelected(id) ? canvas.selectionOrder : [id]
    }

    var canDeleteSelection: Bool { !canvas.selection.isEmpty || canvas.selectedConnectionId != nil }

    func deleteSelection() {
        commitEditing()
        if let connection = canvas.selectedConnectionId {
            deleteConnection(connection)
            return
        }
        delete(canvas.selectionOrder)
    }

    func delete(_ ids: [String]) {
        let live = ids.filter { document.item($0) != nil }
        guard !live.isEmpty else { return }
        if canvas.editing.map({ live.contains($0.itemId) }) ?? false { canvas.editing = nil }
        perform(live.count == 1 ? "Eliminar tarjeta" : "Eliminar \(live.count) tarjetas") { w in
            try w.delete(live)
        }
        canvas.clearSelection()
    }

    func deleteConnection(_ id: String) {
        if canvas.labelEditing?.connectionId == id { canvas.labelEditing = nil }
        perform("Eliminar conexión") { try $0.delete([id]) }
        if canvas.selectedConnectionId == id { canvas.selectedConnectionId = nil }
    }

    func duplicateSelection() {
        duplicate(canvas.selectionOrder)
    }

    /// ⌘D: duplicates cards 30 pt down-right and selects the copies.
    func duplicate(_ ids: [String]) {
        commitEditing()
        let live = ids.filter { document.item($0) != nil }
        guard !live.isEmpty else { return }
        guard let result = perform(live.count == 1 ? "Duplicar tarjeta" : "Duplicar \(live.count) tarjetas", { w in
            try w.duplicateItems(live, dx: 30, dy: 30)
        }) else { return }
        canvas.setSelection(result.value.map(\.id))
    }

    func setColor(_ color: ItemColor?, for ids: [String]) {
        let live = ids.filter { document.item($0) != nil && document.item($0)?.color != color }
        guard !live.isEmpty else { return }
        perform("Cambiar color") { w in
            for id in live { try w.editItem(id, ItemPatch(color: .some(color))) }
        }
    }

    func copyDeepLink(_ id: String) {
        guard let item = document.item(id) else { return }
        Pasteboard.copy(item.deepLink)
        show("Enlace copiado: \(item.deepLink)")
    }

    func copyID(_ id: String) {
        Pasteboard.copy(id)
        show("ID copiado: \(id)")
    }

    func selectAll() {
        canvas.setSelection(document.layout.drawOrder)
    }

    /// Toggles `- [ ]` / `- [x]` on line `line` of a note.
    func toggleChecklist(itemId: String, line: Int) {
        guard canvas.editing?.itemId != itemId, let item = document.item(itemId), item.kind == .note else { return }
        var lines = (item.content.text ?? "").components(separatedBy: "\n")
        guard lines.indices.contains(line), let toggled = MarkdownParser.toggleTask(in: lines[line]) else { return }
        lines[line] = toggled
        let text = lines.joined(separator: "\n")
        perform("Marcar tarea") { try $0.editItem(itemId, ItemPatch(text: text)) }
    }

    /// Double-click / "Abrir": notes and titles start editing, board cards enter their board, ref
    /// cards navigate to their target (centering and flashing card targets), links open in the
    /// browser, videos play inline.
    func openItem(_ id: String) {
        guard let item = document.item(id) else { return }
        switch item.kind {
        case .note, .column:
            startEditing(id)
        case .board:
            guard let info = document.boardCards[id], info.exists else {
                show("El sub-tablero ya no existe", style: .error)
                return
            }
            navigate(to: info.boardId)
        case .ref:
            guard let info = document.refCards[id], let target = info.targetBoardId,
                  (try? store.board(target)) != nil else {
                show("El destino de la referencia ya no existe", style: .error)
                return
            }
            let focusItem = info.exists ? info.targetItemId : nil
            if !info.exists { show("La tarjeta enlazada ya no existe; se abre su tablero", style: .error) }
            navigate(to: target, focusItem: focusItem)
        case .link:
            openExternal(item.content.url)
        case .video:
            // Plays inline; "Abrir en YouTube" (card footer, player, context menu) opens the browser.
            playVideo(id)
        case .image:
            openImage(id)
        }
    }

    func canOpenExternally(_ id: String) -> Bool {
        guard let item = document.item(id) else { return false }
        return item.kind == .link || item.kind == .video
    }

    func openExternal(_ urlString: String?) {
        guard let urlString, let url = URL(string: urlString) else { return }
        if !ExternalOpener.open(url) {
            show("Enlace no compatible: \(url.scheme ?? urlString)", style: .error)
        }
    }

    private func openImage(_ id: String) {
        guard let url = document.images[id]?.assetURL else { return }
        openImageFile(url, title: document.images[id]?.title ?? "Imagen")
    }

    // MARK: - Inline editing

    /// Starts inline editing: note text, or the title of a column / board / link / video / image.
    /// Reference cards cannot be edited (their title is the target's) and open instead.
    func startEditing(_ id: String, creationBatchId: String? = nil) {
        guard let item = document.item(id) else { return }
        if canvas.editing?.itemId == id { return }
        commitEditing()
        commitLabelEditing()
        let state: EditingState
        switch item.kind {
        case .note:
            let text = item.content.text ?? ""
            state = EditingState(itemId: id, mode: .noteText, text: text, original: text, creationBatchId: creationBatchId)
        case .column:
            let title = item.content.title ?? ""
            state = EditingState(itemId: id, mode: .title, text: title, original: title)
        case .board:
            let title = document.boardCards[id]?.title ?? ""
            state = EditingState(itemId: id, mode: .title, text: title, original: title)
        case .link, .video, .image:
            let title = item.content.title ?? ""
            state = EditingState(itemId: id, mode: .title, text: title, original: title)
        case .ref:
            openItem(id)
            return
        }
        canvas.select(id)
        canvas.editing = state
    }

    /// Saves the inline editor (Escape, ⌘↩, click-away). An abandoned empty new note is removed
    /// and its creation is dropped from the undo history.
    func commitEditing() {
        guard let editing = canvas.editing else { return }
        canvas.editing = nil
        canvas.wikiAutocomplete = nil
        guard let item = document.item(editing.itemId) else { return }
        switch editing.mode {
        case .noteText:
            if editing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let creation = editing.creationBatchId {
                perform("Eliminar nota vacía", recordUndo: false) { try $0.delete([item.id]) }
                library.forgetUndo(batchId: creation)
                return
            }
            guard editing.text != editing.original else { return }
            let text = editing.text
            perform("Editar nota") { try $0.editItem(item.id, ItemPatch(text: text)) }
        case .title:
            let title = editing.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title != editing.original else { return }
            if title.isEmpty, item.kind == .column || item.kind == .board { return }
            perform(item.kind == .board ? "Renombrar tablero" : "Editar título") { w in
                try w.editItem(item.id, ItemPatch(title: title))
            }
        }
    }

    /// Updates the editor text (bound to the inline editor views).
    func updateEditingText(_ text: String) {
        guard canvas.editing != nil, canvas.editing?.text != text else { return }
        canvas.editing?.text = text
    }

    // MARK: - Connection labels

    func startLabelEditing(_ connectionId: String) {
        guard let connection = document.connectionsById[connectionId] else { return }
        commitEditing()
        commitLabelEditing()
        canvas.selectConnection(connectionId)
        let label = connection.label ?? ""
        canvas.labelEditing = LabelEditingState(connectionId: connectionId, text: label, original: label)
    }

    func commitLabelEditing() {
        guard let editing = canvas.labelEditing else { return }
        canvas.labelEditing = nil
        let label = editing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label != editing.original, document.connectionsById[editing.connectionId] != nil else { return }
        perform("Editar etiqueta") { w in
            try w.updateConnection(editing.connectionId, ConnectionPatch(label: .some(label.isEmpty ? nil : label)))
        }
    }

    func cancelLabelEditing() {
        canvas.labelEditing = nil
    }
}
