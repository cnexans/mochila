import LienzoCore
import MochilaSyncUI
import SwiftUI

/// Sidebar: board tree with disclosure (ancestors of the current board expand), selection = current
/// board, "Nuevo tablero" / "Nueva carpeta", per-board and per-folder menus (open, new sub-board, rename, «Mover a…»,
/// copy link, export, delete; long press), drag a board or folder onto a folder, a board or «Tableros» to move it,
/// and the "Mapa de tableros", with the footer that says the library is local to this iPad and how it syncs
/// («Mis dispositivos»; `.lienzo` files otherwise). Boards can be dragged onto the canvas (reference card).
struct PadSidebarView: View {
    /// Footer under the board map (iPad mockup), by sync state.
    static func libraryFooter(_ host: SyncAppHost?) -> String {
        let state = host?.service.state
        return SyncFooter.text(consent: state?.consent, devices: state?.devices.count ?? 0, exportExtension: ".lienzo")
            .replacingOccurrences(of: "este dispositivo\n", with: "este iPad · ")
    }

    @Environment(AppModel.self) private var app
    @State private var expanded: Set<String> = []
    @State private var didInitialExpand = false

    var body: some View {
        let tree = app.libraryTree
        List(selection: selection) {
            Section {
                ForEach(tree) { node in
                    PadSidebarNode(node: node, expanded: $expanded)
                }
            } header: {
                PadSidebarRootHeader()
            }
            if let host = app.sync {
                SyncSidebarSection(host: host)
            }
        }
        .listStyle(.sidebar)
        // On the list only: on the whole view it would replace the identifiers of the board map and
        // the footer below it.
        .accessibilityIdentifier(AccessibilityID.sidebar)
        .navigationTitle("Lienzo")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.createBoard(parentId: nil)
                } label: {
                    Label("Nuevo tablero", systemImage: "plus")
                }
                .accessibilityIdentifier(AccessibilityID.sidebarNewBoard)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.createFolder(parentId: nil)
                } label: {
                    Label("Nueva carpeta", systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier(AccessibilityID.sidebarNewFolder)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                BoardMapView()
                Label {
                    Text(Self.libraryFooter(app.sync))
                } icon: {
                    Image(systemName: "ipad.landscape")
                }
                .font(.caption2)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityID.padSidebarLibraryFooter)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            // Opaque: once the board list outgrows the column («Papelera» scrolled under the inset), its rows showed
            // through the transparent inset over the «Mapa de tableros» header.
            .background(.bar)
        }
        // The software keyboard (the pairing screen's QR field, a board title) must not squeeze the sidebar column:
        // with it the board map and footer inset rode up over «Mis dispositivos» and «Papelera».
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear { expandForCurrentBoard(initial: true) }
        .onChange(of: app.navigation.currentBoardId) { _, _ in expandForCurrentBoard(initial: false) }
    }

    private var selection: Binding<String?> {
        Binding(get: { app.sidebarSelection }, set: { app.sidebarSelection = $0 })
    }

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

/// «Tableros» header: dropping a board or folder here moves it to the root.
private struct PadSidebarRootHeader: View {
    @Environment(AppModel.self) private var app
    @State private var targeted = false

    var body: some View {
        Text("Tableros")
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(targeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .dropDestination(for: String.self) { texts, _ in
                app.handleSidebarDrop(texts, onto: .root)
            } isTargeted: { targeted = $0 }
            .accessibilityIdentifier(AccessibilityID.sidebarRoot)
    }
}

private struct PadSidebarNode: View {
    let node: LibraryTreeNode
    @Binding var expanded: Set<String>

    var body: some View {
        if node.children.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded.contains(node.id) },
                set: { open in if open { expanded.insert(node.id) } else { expanded.remove(node.id) } }
            )) {
                ForEach(node.children) { child in
                    PadSidebarNode(node: child, expanded: $expanded)
                }
            } label: {
                row
            }
        }
    }

    @ViewBuilder private var row: some View {
        switch node.content {
        case .folder(let entry): PadSidebarFolderRow(entry: entry, expanded: $expanded)
        case .board(let entry): PadSidebarRow(entry: entry)
        }
    }
}

/// A folder: a tap opens or closes it; long press for its menu. Drop target for boards and folders.
private struct PadSidebarFolderRow: View {
    @Environment(AppModel.self) private var app
    let entry: FolderListEntry
    @Binding var expanded: Set<String>
    @State private var targeted = false

    private var folder: Folder { entry.folder }
    private var nodeId: String { "folder:" + folder.id }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: expanded.contains(nodeId) ? "folder" : "folder.fill")
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 18)
            Text(folder.title)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .contentShape(Rectangle())
        .background(targeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            if expanded.contains(nodeId) { expanded.remove(nodeId) } else { expanded.insert(nodeId) }
        }
        .draggable(SidebarItem.folder(folder.id).dragText)
        .dropDestination(for: String.self) { texts, _ in
            let moved = app.handleSidebarDrop(texts, onto: .folder(folder.id))
            if moved { expanded.insert(nodeId) }
            return moved
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button {
                expanded.insert(nodeId)
                app.createBoard(inFolder: folder.id)
            } label: { Label("Nuevo tablero", systemImage: "plus.square") }
            Button {
                expanded.insert(nodeId)
                app.createFolder(parentId: folder.id)
            } label: { Label("Nueva carpeta", systemImage: "folder.badge.plus") }
            Button { app.sidebarRenamingFolderId = folder.id } label: { Label("Renombrar", systemImage: "pencil") }
            Button { app.requestMove(.folder(folder.id)) } label: { Label("Mover a…", systemImage: "arrow.right.doc.on.clipboard") }
                .accessibilityIdentifier(AccessibilityID.sidebarMenuMoveTo)
            Divider()
            Button(role: .destructive) { app.requestDeleteFolder(folder.id) } label: { Label("Eliminar carpeta…", systemImage: "trash") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Carpeta \(folder.title)")
        .accessibilityIdentifier(AccessibilityID.sidebarFolder(folder.id))
    }
}

private struct PadSidebarRow: View {
    @Environment(AppModel.self) private var app
    let entry: BoardListEntry
    @State private var targeted = false

    private var board: Board { entry.board }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: permissionSymbol)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 18)
            Text(board.title)
                .lineLimit(1)
            Spacer(minLength: 4)
            if entry.itemCount > 0 {
                Text("\(entry.itemCount)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
        }
        .tag(board.id)
        .contentShape(Rectangle())
        .background(targeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .draggable(board.deepLink)
        .dropDestination(for: String.self) { texts, _ in
            app.handleSidebarDrop(texts, onto: .board(board.id))
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button { app.navigate(to: board.id) } label: { Label("Abrir", systemImage: "arrow.right.square") }
            Button { app.createBoard(parentId: board.id) } label: { Label("Nuevo sub-tablero", systemImage: "plus.square.on.square") }
            Button { app.sidebarRenamingId = board.id } label: { Label("Renombrar", systemImage: "pencil") }
            Button { app.requestMove(.board(board.id)) } label: { Label("Mover a…", systemImage: "arrow.right.doc.on.clipboard") }
                .accessibilityIdentifier(AccessibilityID.sidebarMenuMoveTo)
            Button { app.copyBoardLink(board.id) } label: { Label("Copiar enlace", systemImage: "link") }
            Menu {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button(AppModel.exportFormatTitle(format)) { app.exportBoard(board.id, format: format) }
                }
            } label: {
                Label("Exportar", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) { app.requestDeleteBoard(board.id) } label: { Label("Eliminar…", systemImage: "trash") }
        }
        .accessibilityElement(children: .combine)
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
}
