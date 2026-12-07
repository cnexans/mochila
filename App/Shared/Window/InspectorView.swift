import LienzoCore
import SwiftUI

/// Tabs of the right-hand inspector.
enum InspectorTab: String, CaseIterable, Identifiable {
    case info, activity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .info: return "Este tablero"
        case .activity: return "Actividad"
        }
    }
}

/// Right-hand inspector: "Este tablero" (path, id, children, backlinks, outgoing links) and
/// "Actividad" (batches with undo / accept / discard, agent permission).
struct InspectorView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: Binding(get: { app.inspector ?? .info }, set: { app.inspector = $0 })) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            .accessibilityIdentifier(AccessibilityID.inspectorTabPicker)
            Divider()
            switch app.inspector ?? .info {
            case .info: BoardInfoPanel()
            case .activity: ActivityPanel()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.inspector)
    }
}

// MARK: - "Este tablero"

private struct BoardInfoPanel: View {
    @Environment(AppModel.self) private var app
    @State private var info: BoardInfo?

    var body: some View {
        ScrollView {
            if let info, info.board.id == app.navigation.currentBoardId {
                content(info)
                    .padding(14)
            } else if app.navigation.currentBoardId == nil {
                PanelPlaceholder(symbol: "square.grid.2x2", text: "No hay ningún tablero abierto")
            }
        }
        .task(id: reloadKey) { load() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.boardInfoPanel)
    }

    private var reloadKey: String { "\(app.navigation.currentBoardId ?? "-")|\(app.library.revision)" }

    private func load() {
        guard let id = app.navigation.currentBoardId else {
            info = nil
            return
        }
        info = try? app.store.boardInfo(id)
    }

    @ViewBuilder
    private func content(_ info: BoardInfo) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(info.board.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                Text(info.path)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .textSelection(.enabled)
                    .accessibilityIdentifier(AccessibilityID.boardInfoPath)
                HStack(spacing: 6) {
                    Text(info.board.id)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier(AccessibilityID.boardInfoId)
                    Button {
                        app.copyID(info.board.id)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copiar ID para agente")
                    .accessibilityLabel("Copiar ID")
                    .accessibilityIdentifier(AccessibilityID.boardInfoCopyId)
                    Button {
                        app.copyBoardLink(info.board.id)
                    } label: {
                        Image(systemName: "link")
                    }
                    .buttonStyle(.borderless)
                    .help("Copiar enlace lienzo://")
                    .accessibilityLabel("Copiar enlace")
                }
                .foregroundStyle(Theme.secondaryText)
                Text("\(info.itemCount == 1 ? "1 tarjeta" : "\(info.itemCount) tarjetas") · Agentes: \(AppModel.permissionTitle(info.board.permission).lowercased())")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }

            PanelSection(title: "Hijos", count: info.children.count, empty: "Sin sub-tableros") {
                ForEach(info.children, id: \.id) { child in
                    PanelRow(symbol: "square.grid.2x2", title: child.title,
                             subtitle: app.library.entry(child.id).map { $0.itemCount == 1 ? "1 tarjeta" : "\($0.itemCount) tarjetas" }) {
                        app.navigate(to: child.id)
                    }
                    .accessibilityIdentifier(AccessibilityID.boardInfoChild(child.id))
                }
            }

            PanelSection(title: "Enlazado desde", count: info.backlinks.count, empty: "Ningún otro tablero enlaza aquí") {
                ForEach(Array(info.backlinks.enumerated()), id: \.offset) { index, backlink in
                    PanelRow(symbol: symbol(for: backlink.kind), title: backlink.sourceTitle,
                             subtitle: backlink.sourceBoardPath, snippet: backlink.snippet) {
                        app.navigate(to: backlink.sourceBoardId, focusItem: backlink.sourceItemId)
                    }
                    .accessibilityIdentifier(AccessibilityID.boardInfoBacklink(index))
                }
            }

            PanelSection(title: "Enlaza a", count: info.linksTo.count, empty: "Este tablero no enlaza a otros") {
                ForEach(info.linksTo, id: \.id) { node in
                    PanelRow(symbol: node.entity == .board ? "square.grid.2x2" : node.kind.map(CardIcon.symbol(for:)) ?? "doc",
                             title: node.title, subtitle: node.path) {
                        if node.entity == .board {
                            app.navigate(to: node.id)
                        } else {
                            app.navigate(to: node.boardId, focusItem: node.id)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.boardInfoLinksTo(node.id))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func symbol(for kind: LinkKind) -> String {
        switch kind {
        case .child: return "square.grid.2x2"
        case .ref: return "arrow.up.right"
        case .wiki: return "link"
        case .connection: return "arrow.right"
        }
    }
}

// MARK: - Activity

private struct ActivityPanel: View {
    @Environment(AppModel.self) private var app
    @AppStorage("activity.scope.board") private var boardScope = true
    @State private var entries: [ActivityEntry] = []
    @State private var expanded: Set<String> = []

    static let limit = 50

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(12)
            Divider()
            if entries.isEmpty {
                PanelPlaceholder(symbol: "clock.arrow.circlepath", text: "Todavía no hay actividad")
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if pendingCount > 0 { pendingHeader }
                        ForEach(entries) { entry in
                            ActivityRow(entry: entry, isExpanded: expanded.contains(entry.id)) {
                                if expanded.contains(entry.id) { expanded.remove(entry.id) } else { expanded.insert(entry.id) }
                            }
                            Divider()
                        }
                    }
                }
            }
        }
        .task(id: reloadKey) { load() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.activityPanel)
    }

    private var reloadKey: String {
        "\(app.navigation.currentBoardId ?? "-")|\(app.library.revision)|\(boardScope)"
    }

    /// Pending batches are pinned first (library-wide, whatever the scope): see `ActivityDescriber.panelActivities`.
    private func load() {
        let boardId = boardScope ? app.navigation.currentBoardId : nil
        let activities = (try? ActivityDescriber.panelActivities(store: app.store, boardId: boardId, limit: Self.limit)) ?? []
        entries = ActivityDescriber.entries(activities, store: app.store)
    }

    private var pendingCount: Int { entries.filter { $0.batch.status == .pending }.count }

    private var pendingHeader: some View {
        Label(pendingCount == 1 ? "1 lote espera tu confirmación" : "\(pendingCount) lotes esperan tu confirmación",
              systemImage: "exclamationmark.circle")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.agent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .accessibilityIdentifier(AccessibilityID.activityPendingHeader)
    }

    @ViewBuilder private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let board = app.currentBoard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Permisos de los agentes en este tablero")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                    Picker("Permisos de los agentes", selection: Binding(
                        get: { app.library.entry(board.id)?.board.permission ?? board.permission },
                        set: { app.setPermission($0, for: board.id) }
                    )) {
                        ForEach([BoardPermission.free, .confirm, .readonly], id: \.self) { permission in
                            Text(AppModel.permissionTitle(permission)).tag(permission)
                        }
                    }
                    #if os(macOS)
                    .pickerStyle(.radioGroup)
                    #else
                    .pickerStyle(.menu)
                    #endif
                    .labelsHidden()
                    .accessibilityIdentifier(AccessibilityID.activityPermission)
                }
            }
            Picker("Alcance", selection: $boardScope) {
                Text("Este tablero").tag(true)
                Text("Toda la biblioteca").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier(AccessibilityID.activityScope)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ActivityRow: View {
    @Environment(AppModel.self) private var app
    let entry: ActivityEntry
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                avatar
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.actorName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(entry.isAgent ? Theme.agent : Color.primary)
                        if let agent = entry.importedFrom {
                            Text("importado de \(AgentEdit(actor: agent, at: entry.batch.createdAt).displayName)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.agent)
                                .accessibilityIdentifier(AccessibilityID.activityImportedFrom(entry.id))
                        }
                        Text(Self.relativeTime(entry.batch.createdAt))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                        Spacer(minLength: 4)
                        statusBadge
                    }
                    Text(entry.batch.intent.flatMap { $0.isEmpty ? nil : $0 } ?? (entry.lines.first?.text ?? "Cambios"))
                        .font(.system(size: 12))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if !entry.summary.isEmpty {
                        Text(entry.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            Button(action: toggle) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(isExpanded ? "Ocultar cambios" : (entry.lines.count == 1 ? "Ver 1 cambio" : "Ver \(entry.lines.count) cambios"))
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .padding(.leading, 32)
            .accessibilityIdentifier(AccessibilityID.activityChanges(entry.id))
            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(entry.lines) { line in
                        Button {
                            if let item = line.itemId, let board = line.boardId {
                                app.navigate(to: board, focusItem: item)
                            } else if let board = line.boardId, app.library.entry(board) != nil {
                                app.navigate(to: board)
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: line.symbol)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.secondaryText)
                                    .frame(width: 14)
                                Text(line.text)
                                    .font(.system(size: 11))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 32)
            }
            actions
                .padding(.leading, 32)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(entry.batch.status == .pending ? Theme.agent.opacity(0.07) : Color.clear)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.activityBatch(entry.id))
    }

    private var avatar: some View {
        ZStack {
            Circle().fill(entry.isAgent || entry.importedFrom != nil ? Theme.agent : Theme.userAvatar)
            if entry.isAgent || entry.importedFrom != nil {
                Image(systemName: "sparkles").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill").font(.system(size: 11)).foregroundStyle(.white)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var statusBadge: some View {
        switch entry.batch.status {
        case .pending: badge("Pendiente", color: Theme.agent)
        case .undone: badge("Deshecho", color: Theme.secondaryText)
        case .discarded: badge("Descartado", color: Theme.secondaryText)
        case .applied:
            if entry.batch.undoOf != nil { badge("Deshacer", color: Theme.secondaryText) }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().strokeBorder(color.opacity(0.6), lineWidth: 1))
    }

    @ViewBuilder private var actions: some View {
        switch entry.batch.status {
        case .pending:
            HStack(spacing: 8) {
                Button("Aceptar") { app.acceptBatch(entry.id) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.agent)
                    .accessibilityIdentifier(AccessibilityID.activityAccept(entry.id))
                Button("Descartar") { app.discardBatch(entry.id) }
                    .accessibilityIdentifier(AccessibilityID.activityDiscard(entry.id))
            }
            .controlSize(.small)
        case .applied:
            Button {
                app.undoBatchFromActivity(entry.id)
            } label: {
                Label("Deshacer lote", systemImage: "arrow.uturn.backward")
            }
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.activityUndoBatch(entry.id))
        case .undone, .discarded:
            EmptyView()
        }
    }

    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "es")
        formatter.unitsStyle = .short
        return formatter
    }()

    static func relativeTime(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 5 { return "ahora" }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Shared panel pieces

private struct PanelSection<Content: View>: View {
    let title: String
    let count: Int
    let empty: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.secondaryText)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }
            if count == 0 {
                Text(empty)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                VStack(alignment: .leading, spacing: 2) { content() }
            }
        }
    }
}

private struct PanelRow: View {
    let symbol: String
    let title: String
    var subtitle: String?
    var snippet: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.selection)
                    .frame(width: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let snippet, !snippet.isEmpty {
                        Text("“\(snippet)”")
                            .font(.system(size: 11))
                            .italic()
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Color.primary.opacity(0.06) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct PanelPlaceholder: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .light))
            Text(text)
                .font(.system(size: 12))
        }
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
