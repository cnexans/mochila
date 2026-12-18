import LienzoCore
import MochilaSyncUI
import SwiftUI

/// Sidebar: board hierarchy with disclosure, selection = current board, inline rename
/// (double-click or context menu), new board, delete, drag a board onto the canvas to create a
/// reference card.
struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @State private var expanded: Set<String> = []
    @State private var didInitialExpand = false

    var body: some View {
        let tree = BoardTreeNode.build(app.library.boardList)
        List(selection: selection) {
            Section("Tableros") {
                ForEach(tree) { node in
                    SidebarNode(node: node, expanded: $expanded)
                }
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
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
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
        }
        for ancestor in app.document.ancestors { expanded.insert(ancestor.id) }
    }
}

/// One board with its children (recursive disclosure group).
private struct SidebarNode: View {
    let node: BoardTreeNode
    @Binding var expanded: Set<String>

    var body: some View {
        if node.children.isEmpty {
            SidebarRow(entry: node.entry)
        } else {
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(node.children) { child in
                    SidebarNode(node: child, expanded: $expanded)
                }
            } label: {
                SidebarRow(entry: node.entry)
            }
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

private struct SidebarRow: View {
    @Environment(AppModel.self) private var app
    let entry: BoardListEntry
    @State private var draft = ""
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
        .contextMenu {
            Button("Abrir") { app.navigate(to: board.id) }
            Button("Nuevo sub-tablero") { app.createBoard(parentId: board.id) }
            Button("Renombrar") { app.sidebarRenamingId = board.id }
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
