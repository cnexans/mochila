import LienzoCore
import MochilaSyncUI
import SwiftUI

/// Sidebar: board tree with disclosure (ancestors of the current board expand), selection = current
/// board, "Nuevo tablero", per-board menu (open, new sub-board, rename, copy link, export, delete)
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
        let tree = BoardTreeNode.build(app.library.boardList)
        List(selection: selection) {
            Section("Tableros") {
                ForEach(tree) { node in
                    PadSidebarNode(node: node, expanded: $expanded)
                }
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
        }
        for ancestor in app.document.ancestors { expanded.insert(ancestor.id) }
    }
}

private struct PadSidebarNode: View {
    let node: BoardTreeNode
    @Binding var expanded: Set<String>

    var body: some View {
        if node.children.isEmpty {
            PadSidebarRow(entry: node.entry)
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded.contains(node.id) },
                set: { open in if open { expanded.insert(node.id) } else { expanded.remove(node.id) } }
            )) {
                ForEach(node.children) { child in
                    PadSidebarNode(node: child, expanded: $expanded)
                }
            } label: {
                PadSidebarRow(entry: node.entry)
            }
        }
    }
}

private struct PadSidebarRow: View {
    @Environment(AppModel.self) private var app
    let entry: BoardListEntry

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
        .draggable(board.deepLink)
        .contextMenu {
            Button { app.navigate(to: board.id) } label: { Label("Abrir", systemImage: "arrow.right.square") }
            Button { app.createBoard(parentId: board.id) } label: { Label("Nuevo sub-tablero", systemImage: "plus.square.on.square") }
            Button { app.sidebarRenamingId = board.id } label: { Label("Renombrar", systemImage: "pencil") }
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
