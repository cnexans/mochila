import MochilaSyncCore
import MochilaSyncUI
import SwiftUI

/// The main area while «Mis dispositivos» (or the synchronized «Papelera») is selected in the sidebar.
struct SyncDestinationView: View {
    @Environment(AppModel.self) private var app
    let host: SyncAppHost
    let destination: SyncDestination

    var body: some View {
        switch destination {
        case .sync(let route):
            SyncScreen(service: host.service, config: host.config,
                       route: Binding(get: { route }, set: { app.syncDestination = .sync($0) }))
        case .trash:
            VStack(alignment: .leading, spacing: 12) {
                Text("Papelera").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                SyncTrashSection(service: host.service, config: host.config, showsEmpty: true)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.syncTrash)
        }
    }
}

/// «Mis dispositivos» and «Papelera» rows of the board sidebars (macOS and iPad), tagged with
/// `SyncDestination.tag` for the sidebar's `List(selection:)`.
struct SyncSidebarSection: View {
    let host: SyncAppHost

    var body: some View {
        let state = host.service.state
        Section("Mis dispositivos") {
            SyncSidebarThisDevice(config: host.config).tag(SyncDestination.sync(.devices).tag)
            // Without the OS permission paired devices stay reachable, as on the main screen; only «off» hides them.
            if SyncRoute.listsDevices(state.consent) {
                ForEach(state.devices) { d in
                    SyncSidebarDeviceRow(device: d, paused: state.paused, now: host.config.now())
                        .tag(SyncDestination.sync(.status(d.pin.string)).tag)
                }
                SyncSidebarPairRow(hasDevices: !state.devices.isEmpty).tag(SyncDestination.sync(.pairing).tag)
            }
        }
        Section {
            Label("Papelera", systemImage: "trash")
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Papelera")
                .accessibilityIdentifier(AccessibilityID.sidebarSyncTrash)
                .tag(SyncDestination.trash.tag)
        }
    }
}

/// What a board or reference card needs to show «Fuera de la selección».
struct SyncCardContext {
    let host: SyncAppHost
    let extend: (String) -> Void
}

/// «Fuera de la selección» on board and reference cards whose target this device does not keep (PRD «First use»):
/// the card offers «Ampliar selección», which opens «Qué sincronizar»; nothing is fetched silently. Reads the sync
/// state in its own body, so it updates although the canvas cards are `Equatable`.
struct OutOfSelectionBadge: View {
    let context: SyncCardContext?
    let boardId: String?

    var body: some View {
        if let context, let boardId, context.host.outOfSelectionPeer(boardId: boardId) != nil {
            badge(boardId) { context.extend(boardId) }
        }
    }

    private func badge(_ boardId: String, onExtend: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Fuera de la selección")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
                .accessibilityIdentifier(SyncAccessibilityID.outOfSelection(boardId))
            Button("Ampliar selección", action: onExtend)
                .font(.system(size: 11))
                .buttonStyle(.borderless)
                .accessibilityIdentifier(SyncAccessibilityID.extendSelection(boardId))
        }
    }
}

extension AppModel {
    /// «Ampliar selección»: open the pair's draft («Qué sincronizar»). Approval by both devices still applies.
    func extendSelection(boardId: String) {
        guard let host = sync, let peer = host.outOfSelectionPeer(boardId: boardId) else { return }
        syncDestination = .sync(.selection(peer.string))
        Task { @MainActor in await host.service.perform(.editSelection(peer: peer)) }
    }

    /// The `List(selection:)` binding of the sidebars: board ids, or a `SyncDestination` tag.
    var sidebarSelection: String? {
        get { syncDestination?.tag ?? navigation.currentBoardId }
        set {
            guard let id = newValue else { return }
            if let destination = SyncDestination(tag: id) {
                syncDestination = destination
                return
            }
            syncDestination = nil
            guard id != navigation.currentBoardId else { return }
            navigate(to: id)
        }
    }
}
