import Foundation
import LienzoCore

/// Which palette is open.
enum PaletteMode: Equatable {
    /// ⌘F: full-text search across boards (cards and board titles).
    case search
    /// ⌘K: go to a board or run a command (create cards, panels, import/export).
    case quick
    /// ⌘O: go to a board.
    case goToBoard

    var placeholder: String {
        switch self {
        case .search: return "Buscar en tus tableros…"
        case .quick: return "Ir a un tablero o crear algo…"
        case .goToBoard: return "Ir al tablero…"
        }
    }

    var symbol: String {
        switch self {
        case .search: return "magnifyingglass"
        case .quick: return "command"
        case .goToBoard: return "square.grid.2x2"
        }
    }
}

/// Search scope (⌘F).
enum PaletteScope: String, Equatable, CaseIterable {
    case library, board

    var title: String { self == .library ? "Todos los tableros" : "Este tablero" }
}

/// Commands offered by the quick palette.
enum PaletteCommand: Equatable {
    case newNote(text: String?)
    case newColumn
    case newElement(String)
    case showElements
    case showTemplates
    case newChildBoard(title: String?)
    case addLink(url: String?)
    case addVideo
    case addImages
    case tidyConnections
    case search(String)
    case showInspector(InspectorTab)
    case importArchive
    case export(ExportFormat)
}

/// One result row.
struct PaletteEntry: Identifiable, Equatable {
    enum Action: Equatable {
        case openBoard(String)
        case openItem(boardId: String, itemId: String)
        case command(PaletteCommand)
    }

    var id: String
    var symbol: String
    var title: String
    var subtitle: String?
    /// Search snippet with `SearchHit.matchStart` / `matchEnd` (`⟦` `⟧`) around matched terms.
    var snippet: String?
    var action: Action
}

struct PaletteState: Equatable {
    var mode: PaletteMode
    var query = ""
    var scope: PaletteScope = .library
    var selectedIndex = 0
    var results: [PaletteEntry] = []
}

/// ⌘F / ⌘K / ⌘O.
extension AppModel {
    static let paletteSearchLimit = 50

    func openPalette(_ mode: PaletteMode) {
        commitEditing()
        commitLabelEditing()
        rememberSearch()
        var state = PaletteState(mode: mode)
        if mode == .search, let last = lastSearch {
            state.query = last.query
            state.scope = last.scope
        }
        state.results = paletteResults(for: state)
        palette = state
    }

    func closePalette() {
        rememberSearch()
        palette = nil
    }

    private func rememberSearch() {
        if let state = palette, state.mode == .search { lastSearch = (state.query, state.scope) }
    }

    func updatePaletteQuery(_ query: String) {
        guard var state = palette, state.query != query else { return }
        state.query = query
        state.selectedIndex = 0
        state.results = paletteResults(for: state)
        palette = state
    }

    func setPaletteScope(_ scope: PaletteScope) {
        guard var state = palette, state.scope != scope else { return }
        state.scope = scope
        state.selectedIndex = 0
        state.results = paletteResults(for: state)
        palette = state
    }

    func movePaletteSelection(by delta: Int) {
        guard var state = palette, !state.results.isEmpty else { return }
        state.selectedIndex = (state.selectedIndex + delta + state.results.count) % state.results.count
        palette = state
    }

    func selectPaletteEntry(at index: Int) {
        guard var state = palette, state.results.indices.contains(index), state.selectedIndex != index else { return }
        state.selectedIndex = index
        palette = state
    }

    /// Runs the selected (or given) entry and closes the palette (search commands keep it open in
    /// search mode).
    func activatePaletteEntry(at index: Int? = nil) {
        guard let state = palette else { return }
        let i = index ?? state.selectedIndex
        guard state.results.indices.contains(i) else { return }
        let entry = state.results[i]
        if case .command(.search(let query)) = entry.action {
            openPalette(.search)
            updatePaletteQuery(query)
            return
        }
        closePalette()
        switch entry.action {
        case .openBoard(let id):
            navigate(to: id)
        case .openItem(let boardId, let itemId):
            navigate(to: boardId, focusItem: itemId)
        case .command(let command):
            run(command)
        }
    }

    private func run(_ command: PaletteCommand) {
        switch command {
        case .newNote(let text):
            if let text, !text.isEmpty {
                createNote(text: text)
            } else {
                createNote()
            }
        case .newColumn: createColumn()
        case .newElement(let id): if let preset = ElementPreset.named(id) { createElement(preset) }
        case .showElements: showsElements = true
        case .showTemplates: showsTemplates = true
        case .newChildBoard(let title):
            if let title, !title.isEmpty { createChildBoardCard(title: title) } else { createChildBoardCard() }
        case .addLink(let url):
            if let url {
                createLink(from: url, kind: .link)
            } else {
                urlPrompt = .link
            }
        case .addVideo: urlPrompt = .video
        case .addImages: chooseImages()
        case .tidyConnections: tidyConnections()
        case .search(let query):
            openPalette(.search)
            updatePaletteQuery(query)
        case .showInspector(let tab): inspector = tab
        case .importArchive: chooseArchivesToImport()
        case .export(let format): exportBoard(format: format)
        }
    }

    // MARK: - Results

    func paletteResults(for state: PaletteState) -> [PaletteEntry] {
        switch state.mode {
        case .search: return searchResults(query: state.query, scope: state.scope)
        case .goToBoard: return boardResults(query: state.query, limit: Self.paletteSearchLimit)
        case .quick: return quickResults(query: state.query)
        }
    }

    private func searchResults(query: String, scope: PaletteScope) -> [PaletteEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let boardId = scope == .board ? navigation.currentBoardId : nil
        guard let hits = try? store.search(trimmed, boardId: boardId, limit: Self.paletteSearchLimit) else { return [] }
        return hits.map { hit in
            switch hit.entity {
            case .board:
                return PaletteEntry(id: "board.\(hit.id)", symbol: "square.grid.2x2", title: hit.title,
                                    subtitle: hit.boardPath, snippet: nil, action: .openBoard(hit.id))
            default:
                return PaletteEntry(id: "item.\(hit.id)", symbol: hit.kind.map(CardIcon.symbol(for:)) ?? "doc.text",
                                    title: hit.title.isEmpty ? "Sin título" : hit.title, subtitle: hit.boardPath,
                                    snippet: hit.snippet, action: .openItem(boardId: hit.boardId, itemId: hit.id))
            }
        }
    }

    private func boardResults(query: String, limit: Int) -> [PaletteEntry] {
        let list = library.boardList
        let matches = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? Array(list.prefix(limit))
            : WikiAutocomplete.boards(matching: query, in: list, limit: limit)
        return matches.map { entry in
            PaletteEntry(id: "board.\(entry.board.id)", symbol: entry.board.id == navigation.currentBoardId ? "checkmark.square" : "square.grid.2x2",
                         title: entry.board.title, subtitle: entry.path, snippet: nil, action: .openBoard(entry.board.id))
        }
    }

    private func quickResults(query: String) -> [PaletteEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = WikiAutocomplete.fold(trimmed)
        var result = boardResults(query: trimmed, limit: trimmed.isEmpty ? 5 : 8)
            .map { entry -> PaletteEntry in
                var e = entry
                e.title = "Ir a \(entry.title)"
                return e
            }
        let boardOpen = hasBoard
        var commands: [(String, String, PaletteCommand, Bool)] = [
            ("note.text", "Nueva nota", .newNote(text: nil), boardOpen),
            ("square.on.circle", "Elementos…", .showElements, boardOpen),
            ("rectangle.3.group", "Plantillas…", .showTemplates, true),
            ("rectangle.split.3x1", "Nueva columna", .newColumn, boardOpen),
            ("square.grid.2x2", "Nuevo sub-tablero", .newChildBoard(title: nil), boardOpen),
            ("link", "Añadir enlace…", .addLink(url: nil), boardOpen),
            ("play.rectangle", "Añadir video de YouTube…", .addVideo, boardOpen),
            ("photo", "Añadir imágenes…", .addImages, boardOpen),
            ("wand.and.stars", "Ordenar flechas", .tidyConnections, boardOpen && !document.connectionsById.isEmpty),
            ("info.circle", "Mostrar «Este tablero»", .showInspector(.info), boardOpen),
            ("clock.arrow.circlepath", "Mostrar actividad", .showInspector(.activity), true),
            ("square.and.arrow.down", "Importar archivo .lienzo…", .importArchive, true),
            ("doc.plaintext", "Exportar tablero como Markdown…", .export(.md), boardOpen),
            ("curlybraces", "Exportar tablero como JSON…", .export(.json), boardOpen),
            ("shippingbox", "Exportar tablero como archivo .lienzo…", .export(.lienzo), boardOpen),
        ]
        commands = commands.filter { $0.3 && (folded.isEmpty || WikiAutocomplete.fold($0.1).contains(folded)) }
        result += commands.enumerated().map { index, command in
            PaletteEntry(id: "command.\(index).\(command.1)", symbol: command.0, title: command.1, subtitle: nil,
                         snippet: nil, action: .command(command.2))
        }
        guard !trimmed.isEmpty else { return result }
        if boardOpen {
            result += ElementPreset.search(trimmed).filter { $0.look != nil }.prefix(5).map { preset in
                PaletteEntry(id: "element.\(preset.id)", symbol: "square.on.circle", title: "Añadir \(preset.title.lowercased())",
                             subtitle: nil, snippet: nil, action: .command(.newElement(preset.id)))
            }
        }
        var dynamic: [PaletteEntry] = []
        if boardOpen, URLTools.looksLikeURL(trimmed), let url = URLTools.normalize(trimmed) {
            let isVideo = YouTube.videoId(from: url) != nil
            dynamic.append(PaletteEntry(id: "dynamic.link", symbol: isVideo ? "play.rectangle" : "link",
                                        title: isVideo ? "Añadir video «\(trimmed)»" : "Añadir enlace «\(trimmed)»",
                                        subtitle: nil, snippet: nil, action: .command(.addLink(url: url))))
        }
        if boardOpen {
            dynamic.append(PaletteEntry(id: "dynamic.note", symbol: "note.text", title: "Nueva nota «\(trimmed)»",
                                        subtitle: nil, snippet: nil, action: .command(.newNote(text: trimmed))))
            if !trimmed.contains("/"), !trimmed.contains("\n") {
                dynamic.append(PaletteEntry(id: "dynamic.board", symbol: "plus.square.on.square",
                                            title: "Nuevo sub-tablero «\(trimmed)»", subtitle: nil, snippet: nil,
                                            action: .command(.newChildBoard(title: trimmed))))
            }
        }
        dynamic.append(PaletteEntry(id: "dynamic.search", symbol: "magnifyingglass", title: "Buscar «\(trimmed)»",
                                    subtitle: "En todos los tableros", snippet: nil, action: .command(.search(trimmed))))
        return result + dynamic
    }
}

/// Converts FTS snippets (`⟦match⟧` markers, `SearchHit.matchStart/matchEnd`) into attributed text with bold
/// matches. Other brackets (`[[wiki]]`, markdown) are kept as text.
enum SnippetFormatter {
    static func attributed(_ snippet: String) -> AttributedString {
        var result = AttributedString()
        var buffer = ""
        var inMatch = false
        func flush() {
            guard !buffer.isEmpty else { return }
            var part = AttributedString(buffer)
            if inMatch { part.inlinePresentationIntent = .stronglyEmphasized }
            result += part
            buffer = ""
        }
        let start = Character(SearchHit.matchStart), end = Character(SearchHit.matchEnd)
        for character in snippet {
            if character == start && !inMatch {
                flush()
                inMatch = true
            } else if character == end && inMatch {
                flush()
                inMatch = false
            } else {
                buffer.append(character)
            }
        }
        flush()
        return result
    }
}
