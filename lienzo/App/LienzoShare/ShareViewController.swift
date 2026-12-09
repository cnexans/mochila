import LienzoCore
import SwiftUI
import UIKit

/// Principal class of the "Guardar en Lienzo" Share Extension: hosts `ShareView`.
final class ShareViewController: UIViewController {
    private var model: ShareModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        self.model = model
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

/// State of the extension: what was shared, the boards of the library, the chosen board.
@Observable
@MainActor
final class ShareModel {
    enum Phase: Equatable {
        case loading, ready, saving
        /// The cards are saved; their link previews are being fetched (at most `previewBudget`).
        case fetchingPreviews
        case failed(String)
    }

    /// How long the sheet waits for link previews after saving before it closes. Previews still loading
    /// then are completed by the app (`LinkPreviewQueue`).
    nonisolated static let previewBudget: TimeInterval = 8

    private(set) var phase: Phase = .loading
    private(set) var contents: [SharedContent] = []
    /// Small previews of the shared images, by index in `contents` (built once, see `load`).
    private(set) var thumbnails: [Int: UIImage] = [:]
    private(set) var boards: [BoardListEntry] = []
    var selectedBoardId: String?
    var query = ""
    /// Why the last Guardar / "Crear tablero" failed (Spanish). The sheet stays usable: the person
    /// can retry or pick another board.
    private(set) var errorMessage: String?
    /// Set once the cards are written (the extension then closes).
    private(set) var didSave = false

    private weak var context: NSExtensionContext?
    private var store: LienzoStore?
    private let inputItems: [NSExtensionItem]?
    private let location: LibraryLocation?
    private let previewer: LinkPreviewer
    private let defaults: UserDefaults
    private let previewBudget: TimeInterval

    /// `inputItems`, `location`, `previewer`, `defaults` and `previewBudget` replace the extension context's
    /// items, the library the app last opened, the network, the app group's defaults and the wait for
    /// previews in tests.
    init(context: NSExtensionContext?, inputItems: [NSExtensionItem]? = nil, location: LibraryLocation? = nil,
         previewer: LinkPreviewer = LinkPreviewer(), defaults: UserDefaults = PadLibrary.sharedDefaults,
         previewBudget: TimeInterval = ShareModel.previewBudget) {
        self.context = context
        self.inputItems = inputItems
        self.location = location
        self.previewer = previewer
        self.defaults = defaults
        self.previewBudget = previewBudget
    }

    var summary: String { ShareImporter.summary(of: contents) }

    /// Shared files that will not be saved (not images Lienzo can show).
    var unsupportedNames: [String] {
        contents.compactMap { content in
            if case .unsupported(let name) = content { return name ?? "Archivo sin nombre" }
            return nil
        }
    }

    /// "«portada.psd» no es una imagen y no se guardará."
    var unsupportedNotice: String? {
        let names = unsupportedNames
        guard !names.isEmpty else { return nil }
        let list = names.map { "«\($0)»" }
        if list.count == 1 { return "\(list[0]) no es una imagen y no se guardará." }
        return "\(list.dropLast().joined(separator: ", ")) y \(list[list.count - 1]) no son imágenes y no se guardarán."
    }

    /// Boards matching the search (title or path, accent- and case-insensitive), tree order.
    var filteredBoards: [BoardListEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return boards }
        let folded = Self.fold(q)
        return boards.filter { Self.fold($0.board.title).contains(folded) || Self.fold($0.path).contains(folded) }
    }

    /// Title offered by "Crear tablero «…»" (search text that matches no board title exactly).
    var newBoardTitle: String? {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.contains("/"), !title.contains("\n"),
              !boards.contains(where: { Self.fold($0.board.title) == Self.fold(title) }) else { return nil }
        return title
    }

    var canSave: Bool { phase == .ready && selectedBoardId != nil && contents.contains(where: \.isSavable) }

    func load() async {
        do {
            let store = try LienzoStore(location: location ?? PadLibrary.extensionLocation(defaults: defaults))
            store.postsNotifications = false
            self.store = store
            boards = try store.boardList()
            selectedBoardId = PadLibrary.preferredShareBoard(among: boards.map(\.board.id), defaults: defaults)
        } catch {
            phase = .failed("No se pudo abrir la biblioteca de Lienzo. Abre la app una vez y vuelve a intentarlo.")
            return
        }
        ShareImporter.removeSpooledImages()
        let items = inputItems ?? context?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        contents = await ShareImporter.contents(from: items)
        if contents.contains(where: \.isSavable) {
            phase = .ready
        } else {
            let reason = unsupportedNotice.map { " " + $0 } ?? ""
            phase = .failed("No hay nada que Lienzo pueda guardar en lo que compartiste.\(reason)")
        }
        thumbnails = await Self.thumbnails(of: contents)
    }

    /// 44 pt previews (3× = 132 px) made by ImageIO off the main thread: the view never decodes a
    /// full image (`ShareImporter` "Images").
    private static func thumbnails(of contents: [SharedContent]) async -> [Int: UIImage] {
        await Task.detached(priority: .userInitiated) {
            var result: [Int: UIImage] = [:]
            for (index, content) in contents.enumerated() {
                guard case .image(let data, _) = content, let image = ShareImporter.thumbnail(of: data) else { continue }
                result[index] = UIImage(cgImage: image)
            }
            return result
        }.value
    }

    /// Creates a root board named after the search text and selects it.
    func createBoard() {
        guard let store, let title = newBoardTitle else { return }
        do {
            let board = try store.write(actor: Actor.user, intent: "Nuevo tablero") { try $0.createBoard(title: title) }.value.board
            boards = try store.boardList()
            selectedBoardId = board.id
            query = ""
            errorMessage = nil
        } catch {
            errorMessage = "No se pudo crear el tablero: \(UserFacingError.message(for: error))"
        }
    }

    /// Writes what was shared on the chosen board at once, waits up to `previewBudget` for the link
    /// previews (they land in the same batch) and closes the extension; previews not finished by then are
    /// completed by the app. A failure (busy library, board deleted in the meantime…) is shown in Spanish
    /// and the sheet goes back to `.ready`, with the board list reloaded, so Guardar can be pressed again.
    func save() async {
        guard canSave, let store, let boardId = selectedBoardId else { return }
        phase = .saving
        errorMessage = nil
        do {
            let saved = try await ShareImporter.write(contents, to: boardId, store: store)
            didSave = true
            defaults.set(boardId, forKey: PadLibrary.lastShareBoardKey)
            ShareImporter.removeSpooledImages()
            if !saved.linkIds.isEmpty, previewer.isEnabled {
                phase = .fetchingPreviews
                await ShareImporter.fillPreviews(saved, store: store, previewer: previewer,
                                                 queue: LinkPreviewQueue(defaults: defaults), budget: previewBudget)
            }
            context?.completeRequest(returningItems: nil)
        } catch {
            errorMessage = "No se pudo guardar en Lienzo: \(UserFacingError.message(for: error))"
            if let list = try? store.boardList() {
                boards = list
                if !list.contains(where: { $0.board.id == selectedBoardId }) { selectedBoardId = nil }
            }
            phase = .ready
        }
    }

    func cancel() {
        ShareImporter.removeSpooledImages()
        context?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    /// Text of the error section: why nothing can be saved, else why the last attempt failed.
    var failureMessage: String? {
        if case .failed(let message) = phase { return message }
        return errorMessage
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es"))
    }
}

/// "Guardar en Lienzo": what is being saved, the board picker (search + create) and Guardar.
struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            List {
                Section("Contenido") {
                    Label(model.summary, systemImage: "tray.and.arrow.down")
                        .accessibilityIdentifier(ShareAccessibilityID.summary)
                    ForEach(Array(model.contents.enumerated()), id: \.offset) { index, content in
                        preview(content, thumbnail: model.thumbnails[index])
                    }
                }
                Section("Tablero") {
                    TextField("Buscar o crear tablero", text: $model.query)
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier(ShareAccessibilityID.search)
                    if let title = model.newBoardTitle {
                        Button {
                            model.createBoard()
                        } label: {
                            Label("Crear tablero «\(title)»", systemImage: "plus.square.on.square")
                        }
                    }
                    ForEach(model.filteredBoards, id: \.board.id) { entry in
                        Button {
                            model.selectedBoardId = entry.board.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.board.title).foregroundStyle(Color.primary)
                                    if entry.depth > 0 {
                                        Text(entry.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if model.selectedBoardId == entry.board.id {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier(ShareAccessibilityID.board(entry.board.id))
                        .accessibilityAddTraits(model.selectedBoardId == entry.board.id ? .isSelected : [])
                    }
                }
                if model.phase == .fetchingPreviews {
                    Section {
                        Label("Guardado. Obteniendo la vista previa…", systemImage: "checkmark.circle")
                            .accessibilityIdentifier(ShareAccessibilityID.fetchingPreviews)
                    }
                }
                if let message = model.failureMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier(ShareAccessibilityID.error)
                    }
                }
            }
            .navigationTitle("Guardar en Lienzo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { model.cancel() }
                        .accessibilityIdentifier(ShareAccessibilityID.cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.phase == .saving || model.phase == .fetchingPreviews {
                        ProgressView()
                    } else {
                        Button("Guardar") { Task { await model.save() } }
                            .disabled(!model.canSave)
                            .accessibilityIdentifier(ShareAccessibilityID.save)
                    }
                }
            }
            .overlay {
                if model.phase == .loading { ProgressView() }
            }
        }
        .accessibilityIdentifier(ShareAccessibilityID.view)
    }

    @ViewBuilder
    private func preview(_ content: SharedContent, thumbnail: UIImage?) -> some View {
        switch content {
        case .url(let url, let title):
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).lineLimit(2) }
                Text(url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        case .image(_, let name):
            HStack {
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(name ?? "Imagen").lineLimit(1)
            }
        case .text(let text):
            Text(text).lineLimit(3)
        case .unsupported(let name):
            HStack {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? "Archivo sin nombre").lineLimit(1)
                    Text("No es una imagen: no se guardará").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(ShareAccessibilityID.unsupported)
        }
    }
}
