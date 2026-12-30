import LienzoCore
import MochilaSyncUI
import SwiftUI

/// Sidebar: folders and the board hierarchy with disclosure, selection = current board, inline rename
/// (double-click or context menu), new board / folder, delete, «Mover a…». Dragging a board onto the canvas
/// creates a reference card; dragging a board or folder onto a folder, a board or the «Tableros» header moves it
/// there (docs/SPEC.md «Folders»).
struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @State private var expanded: Set<String> = []
    @State private var didInitialExpand = false

    var body: some View {
        let tree = app.libraryTree
        List(selection: selection) {
            Section {
                ForEach(tree) { node in
                    SidebarNode(node: node, expanded: $expanded)
                }
            } header: {
                SidebarRootHeader()
            }
            if let host = app.sync {
                SyncSidebarSection(host: host)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                BoardMapView()
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                HStack {
                    Button {
                        app.createBoard(parentId: nil)
                    } label: {
                        Label("Nuevo tablero", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Nuevo tablero raíz (⇧⌘N)")
                    .accessibilityIdentifier(AccessibilityID.sidebarNewBoard)
                    Spacer()
                    Button {
                        app.createFolder(parentId: nil)
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Nueva carpeta")
                    .accessibilityLabel("Nueva carpeta")
                    .accessibilityIdentifier(AccessibilityID.sidebarNewFolder)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                // Dropping a board or folder here moves it to the root.
                .dropDestination(for: String.self) { texts, _ in app.handleSidebarDrop(texts, onto: .root) }
            }
        }
        .onAppear { expandForCurrentBoard(initial: true) }
        .onChange(of: app.navigation.currentBoardId) { _, _ in expandForCurrentBoard(initial: false) }
        .accessibilityIdentifier(AccessibilityID.sidebar)
    }

    private var selection: Binding<String?> {
        Binding(get: { app.sidebarSelection }, set: { app.sidebarSelection = $0 })
    }

    /// Expands the ancestors of the current board (and the roots on first appearance).
    private func expandForCurrentBoard(initial: Bool) {
        if initial, !didInitialExpand {
            didInitialExpand = true
            for entry in app.library.boardList where entry.depth == 0 { expanded.insert(entry.board.id) }
            for entry in app.library.folderList where entry.depth == 0 { expanded.insert("folder:" + entry.folder.id) }
        }
        for ancestor in app.document.ancestors { expanded.insert(ancestor.id) }
        for id in app.sidebarExpansionIds(forBoard: app.navigation.currentBoardId) { expanded.insert(id) }
    }
}

/// «Tableros» section header: a drop target that moves boards and folders to the root.
private struct SidebarRootHeader: View {
    @Environment(AppModel.self) private var app
    @State private var targeted = false

    var body: some View {
        Text("Tableros")
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(targeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .dropDestination(for: String.self) { texts, _ in
                app.handleSidebarDrop(texts, onto: .root)
            } isTargeted: { targeted = $0 }
            .help("Suelta aquí un tablero o una carpeta para moverlo a la raíz")
            .accessibilityIdentifier(AccessibilityID.sidebarRoot)
    }
}

/// One folder or board with its children (recursive disclosure group).
private struct SidebarNode: View {
    let node: LibraryTreeNode
    @Binding var expanded: Set<String>

    var body: some View {
        if node.children.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(node.children) { child in
                    SidebarNode(node: child, expanded: $expanded)
                }
            } label: {
                row
            }
        }
    }

    @ViewBuilder private var row: some View {
        switch node.content {
        case .folder(let entry): SidebarFolderRow(entry: entry, expanded: $expanded)
        case .board(let entry): SidebarRow(entry: entry)
        }
    }

    private var isExpanded: Binding<Bool> {
        Binding(
            get: { expanded.contains(node.id) },
            set: { open in
                if open { expanded.insert(node.id) } else { expanded.remove(node.id) }
            }
        )
    }
}

/// A folder: no canvas; a click opens or closes it. Drop target for boards and folders.
private struct SidebarFolderRow: View {
    @Environment(AppModel.self) private var app
    let entry: FolderListEntry
    @Binding var expanded: Set<String>
    @State private var draft = ""
    @State private var targeted = false
    @FocusState private var fieldFocused: Bool

    private var folder: Folder { entry.folder }
    private var nodeId: String { "folder:" + folder.id }
    private var isRenaming: Bool { app.sidebarRenamingFolderId == folder.id }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: expanded.contains(nodeId) ? "folder" : "folder.fill")
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 16)
            if isRenaming {
                TextField("Nombre de la carpeta", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { app.sidebarRenamingFolderId = nil }
                    .onChange(of: fieldFocused) { _, focused in if !focused { commitRename() } }
                    .onAppear {
                        draft = folder.title
                        DispatchQueue.main.async { fieldFocused = true }
                    }
                    .accessibilityIdentifier(AccessibilityID.sidebarFolderRenameField)
            } else {
                Text(folder.title)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
        }
        .contentShape(Rectangle())
        .background(targeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .simultaneousGesture(TapGesture(count: 1).onEnded {
            guard !isRenaming else { return }
            if expanded.contains(nodeId) { expanded.remove(nodeId) } else { expanded.insert(nodeId) }
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { app.sidebarRenamingFolderId = folder.id })
        .draggable(SidebarItem.folder(folder.id).dragText)
        .dropDestination(for: String.self) { texts, _ in
            let moved = app.handleSidebarDrop(texts, onto: .folder(folder.id))
            if moved { expanded.insert(nodeId) }
            return moved
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Nuevo tablero") {
                expanded.insert(nodeId)
                app.createBoard(inFolder: folder.id)
            }
            Button("Nueva carpeta") {
                expanded.insert(nodeId)
                app.createFolder(parentId: folder.id)
            }
            Button("Renombrar") { app.sidebarRenamingFolderId = folder.id }
            Button("Mover a…") { app.requestMove(.folder(folder.id)) }
                .accessibilityIdentifier(AccessibilityID.sidebarMenuMoveTo)
            Divider()
            Button("Eliminar carpeta…", role: .destructive) { app.requestDeleteFolder(folder.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Carpeta \(folder.title)")
        .accessibilityIdentifier(AccessibilityID.sidebarFolder(folder.id))
    }

    private func commitRename() {
        guard app.sidebarRenamingFolderId == folder.id else { return }
        app.sidebarRenamingFolderId = nil
        app.renameFolder(folder.id, to: draft)
    }
}

private struct SidebarRow: View {
    @Environment(AppModel.self) private var app
    let entry: BoardListEntry
    @State private var draft = ""
    @State private var targeted = false
    @FocusState private var fieldFocused: Bool

    private var board: Board { entry.board }
    private var isRenaming: Bool { app.sidebarRenamingId == board.id }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: permissionSymbol)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 16)
            if isRenaming {
                TextField("Nombre del tablero", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { app.sidebarRenamingId = nil }
                    .onChange(of: fieldFocused) { _, focused in if !focused { commitRename() } }
                    .onAppear {
                        draft = board.title
                        DispatchQueue.main.async { fieldFocused = true }
                    }
                    .accessibilityIdentifier(AccessibilityID.sidebarRenameField)
            } else {
                Text(board.title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if entry.itemCount > 0 {
                    Text("\(entry.itemCount)")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                        .monospacedDigit()
                }
            }
        }
        .tag(board.id)
        .contentShape(Rectangle())
        .background(targeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
        // A click opens the board explicitly: the List's own selection does not react to clicks on rows
        // that are DisclosureGroup labels and carry `.draggable` (macOS 26), so boards with sub-boards
        // could not be opened with a click. Double-click renames.
        .simultaneousGesture(TapGesture(count: 1).onEnded {
            guard !isRenaming else { return }
            app.syncDestination = nil
            guard board.id != app.navigation.currentBoardId else { return }
            app.navigate(to: board.id)
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { app.sidebarRenamingId = board.id })
        .draggable(board.deepLink)
        // A board or folder dropped here: a board becomes a sub-board (folders only go into folders).
        .dropDestination(for: String.self) { texts, _ in
            app.handleSidebarDrop(texts, onto: .board(board.id))
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Abrir") { app.navigate(to: board.id) }
            Button("Nuevo sub-tablero") { app.createBoard(parentId: board.id) }
            Button("Renombrar") { app.sidebarRenamingId = board.id }
            Button("Mover a…") { app.requestMove(.board(board.id)) }
                .accessibilityIdentifier(AccessibilityID.sidebarMenuMoveTo)
            Button("Copiar enlace") { app.copyBoardLink(board.id) }
            Menu("Exportar") {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button("\(AppModel.exportFormatTitle(format))…") { app.exportBoard(board.id, format: format) }
                }
            }
            Divider()
            Button("Eliminar…", role: .destructive) { app.requestDeleteBoard(board.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(board.title)
        .accessibilityIdentifier(AccessibilityID.sidebarBoard(board.id))
    }

    private var permissionSymbol: String {
        switch board.permission {
        case .free: return "square.grid.2x2"
        case .confirm: return "checkmark.shield"
        case .readonly: return "lock"
        }
    }

    private func commitRename() {
        guard app.sidebarRenamingId == board.id else { return }
        app.sidebarRenamingId = nil
        app.renameBoard(board.id, to: draft)
    }
}
