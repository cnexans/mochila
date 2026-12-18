import MochilaSyncCore
import SwiftUI

/// The sync screens of the main area (docs/2026/12-15-sincronizacion-local/ui): «Mis dispositivos», pairing,
/// «Qué sincronizar» and the pair's status. Driven only by `SyncService`: the app's SyncController in the product, a
/// `FakeSyncService` in Debug UI tests and previews. Every control has a `SyncAccessibilityID`.
public struct SyncScreen: View {
    let service: any SyncService
    let config: SyncUIConfig
    @Binding var route: SyncRoute
    @State private var notices = SyncNotices()
    private var notice: String? { notices.shown }
    /// Off for offscreen renders (ImageRenderer draws no ScrollView content).
    var scrolls = true

    public init(service: any SyncService, config: SyncUIConfig, route: Binding<SyncRoute>) {
        self.service = service
        self.config = config
        _route = route
    }

    private var state: SyncServiceState { service.state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            networkLine
            if scrolls {
                ScrollView { page }
            } else {
                page
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SyncAccessibilityID.screen)
        .onChange(of: route) { _, _ in notices.routeChanged() }
        .onChange(of: state.pairing) { _, pairing in
            // A confirmed pairing continues to «Qué sincronizar», which starts with nothing selected.
            if case .paired(let d) = pairing, route == .pairing { route = .selection(d.pin.string) }
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 18) {
            content
            if let notice {
                NoticeView(text: notice).accessibilityIdentifier(SyncAccessibilityID.notice)
            }
            ForEach(state.detached) { item in
                DetachedNotice(item: item) { perform(.dismissError(id: item.id)) }
            }
            ForEach(Self.pageErrors(state, route: route)) { error in
                HStack(alignment: .top) {
                    NoticeView(text: error.message, warning: true)
                    Button("Cerrar") { perform(.dismissError(id: error.id)) }.syncRowAction()
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(SyncAccessibilityID.error)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var networkLine: some View {
        let (symbol, text): (String, String) = switch state.consent {
        case .off: ("wifi.slash", "Sincronización local desactivada")
        case .permissionDenied: ("wifi.exclamationmark", "Sin acceso a la red local")
        case .on: (state.paused ? "pause.circle" : "wifi", state.paused ? "Red local · En pausa" : "Red local")
        }
        return Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 32)
            .padding(.top, 16)
    }

    @ViewBuilder private var content: some View {
        // Without the OS permission the screens stay reachable (devices, «Desactivar sincronización», the offline
        // explanation); only «off» replaces them with the consent page.
        if route.showsConsentPage(state.consent) {
            ConsentView(config: config, consent: state.consent) { perform(.setEnabled(true)) }
        } else {
            switch route {
            case .devices:
                DevicesView(state: state, config: config, route: $route, perform: perform)
            case .pairing:
                PairingView(state: state, config: config, route: $route, perform: perform)
            case .selection(let pin):
                if let device = device(pin) {
                    SelectionView(service: service, device: device, config: config, route: $route,
                                  carriedNotice: $notices.carried)
                } else {
                    missingDevice
                }
            case .status(let pin):
                if let device = device(pin) {
                    StatusView(service: service, state: state, device: device, config: config, route: $route,
                               notice: $notices.shown, perform: perform)
                } else {
                    missingDevice
                }
            case .review(let id):
                if let review = state.reviews.first(where: { $0.id.string == id }) {
                    // One view identity per review: the pick of review A («mi versión») never carries into review B,
                    // which starts at «Conservar ambas» like Android (keyed by the review ID there too).
                    ReviewView(service: service, review: review, config: config, notice: $notices.shown, perform: perform)
                        .id(review.id)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Title(SyncStateText.reviewTitle)
                        if notice == nil { Text(SyncStateText.resolvedEmpty).foregroundStyle(.secondary) }
                        Button("Volver") { route = .devices }
                            .accessibilityIdentifier(SyncAccessibilityID.reviewBack)
                    }
                }
            }
        }
    }

    private var missingDevice: some View {
        VStack(alignment: .leading, spacing: 12) {
            Title("Dispositivo no vinculado")
            Text("Este dispositivo ya no está vinculado. Las copias locales se conservan.")
            Button("Vincular dispositivo") { route = .pairing }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(SyncAccessibilityID.devicesPair)
        }
    }

    private func device(_ pin: String) -> SyncDeviceSummary? { state.devices.first { $0.pin.string == pin } }

    /// The page's error cards: on a device page, the error that page already shows as its status («Revisá …» with the
    /// message as its detail) is not repeated as a card (fix round 3).
    static func pageErrors(_ state: SyncServiceState, route: SyncRoute) -> [SyncUserError] {
        guard case .status(let pin) = route, let d = state.devices.first(where: { $0.pin.string == pin }),
              case .error(let shown) = d.status else { return state.errors }
        return state.errors.filter { $0.id != shown.id }
    }

    private func perform(_ action: SyncServiceAction) {
        Task { @MainActor in await service.perform(action) }
    }
}

// MARK: Pieces

struct Title: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(SyncAccessibilityID.title)
    }
}

struct NoticeView: View {
    let text: String
    var warning = false
    var body: some View {
        Text(text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(warning ? Color.orange.opacity(0.14) : Color.accentColor.opacity(0.1)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            // VoiceOver hears a state change (completed, cancelled, restored, an error) without moving focus.
            .onAppear { AccessibilityNotification.Announcement(text).post() }
            .onChange(of: text) { _, now in AccessibilityNotification.Announcement(now).post() }
    }
}

struct InfoRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    var id: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id ?? "")
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 6)
    }
}

extension InfoRow where Trailing == EmptyView {
    init(symbol: String, title: String, detail: String, id: String? = nil) {
        self.init(symbol: symbol, title: title, detail: detail, id: id) { EmptyView() }
    }
}

/// A confirmation in a sheet (controls with identifiers; system alerts hide them on macOS).
struct ConfirmSheet: View {
    let title: String
    let message: String
    let confirm: String
    var destructive = false
    let confirmID: String
    let cancelID: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(message).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancelar", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(cancelID)
                Button(confirm, role: destructive ? .destructive : nil, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(destructive ? .red : .accentColor)
                    .accessibilityIdentifier(confirmID)
            }
        }
        .padding(24)
        .frame(minWidth: 320, idealWidth: 420)
    }
}

// MARK: Consent

struct ConsentView: View {
    let config: SyncUIConfig
    let consent: SyncConsentState
    /// Inside «Mis dispositivos», whose title is already the page header.
    var embedded = false
    let enable: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !embedded { Title("Sincronizar mis dispositivos") }
            Text("\(config.appName) puede sincronizar tu biblioteca con tus otros dispositivos en la misma red local o en el punto de acceso de tu teléfono. Sin cuentas ni nube.")
            Text("Hasta que la actives, \(config.appName) no busca, anuncia ni recibe nada en la red.")
                .foregroundStyle(.secondary)
            if consent == .permissionDenied {
                NoticeView(text: SyncUserError.Code.permissionDenied.defaultMessage, warning: true)
            } else {
                Button("Activar sincronización local", action: enable)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(SyncAccessibilityID.enable)
            }
        }
    }
}

// MARK: Mis dispositivos

struct DevicesView: View {
    let state: SyncServiceState
    let config: SyncUIConfig
    @Binding var route: SyncRoute
    let perform: (SyncServiceAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Mis dispositivos")
            if state.consent == .off {
                ConsentView(config: config, consent: state.consent, embedded: true) { perform(.setEnabled(true)) }
            } else {
                if state.consent == .permissionDenied {
                    NoticeView(text: SyncUserError.Code.permissionDenied.defaultMessage, warning: true)
                        .accessibilityIdentifier(SyncAccessibilityID.permissionDenied)
                }
                Text("Cada dispositivo guarda una copia editable de lo que elijas. Sincronizan cuando ambas apps están abiertas en la misma red.")
                    .foregroundStyle(.secondary)
                InfoRow(symbol: config.thisDeviceName.contains("Mac") ? "laptopcomputer" : "ipad",
                        title: "Este dispositivo · \(config.thisDeviceName)",
                        detail: SyncFreeSpace.availableBytes().map(SyncText.freeSpace(bytes:)) ?? "Espacio desconocido")
                Divider()
                if state.devices.isEmpty {
                    Text("Todavía no vinculaste ningún dispositivo.").foregroundStyle(.secondary)
                }
                ForEach(state.reviews) { r in
                    ReviewRow(review: r) { route = .review(r.id.string) }
                }
                ForEach(state.devices) { d in
                    InfoRow(symbol: d.platform.symbol, title: d.name,
                            detail: SyncText.sidebarDetail(d, paused: state.paused, now: config.now()) + " · "
                                + SyncText.documents(d.documents, noun: config.documentNoun),
                            id: SyncAccessibilityID.devicesRow(d.pin.string)) {
                        Button("Ver") { route = .status(d.pin.string) }.syncRowAction()
                            .accessibilityLabel("Ver \(d.name)")
                    }
                }
                HStack {
                    Button(state.devices.isEmpty ? "Vincular dispositivo" : "Vincular otro") { route = .pairing }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(SyncAccessibilityID.devicesPair)
                    Spacer()
                    Button("Desactivar sincronización") { perform(.setEnabled(false)) }
                        .accessibilityIdentifier(SyncAccessibilityID.disable)
                }
            }
        }
    }
}

// MARK: Pairing

struct PairingView: View {
    let state: SyncServiceState
    let config: SyncUIConfig
    @Binding var route: SyncRoute
    let perform: (SyncServiceAction) -> Void
    @State private var scanning = false
    @State private var scanError: String?
    @State private var e2ePayload = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch state.pairing {
            case .idle, .paired, .failed:
                if scanning { scanner } else { options }
            case .scanning:
                scanner
            case .showingQR(let text, let expiresAt):
                qr(text: text, expiresAt: expiresAt)
            case .connecting(let name):
                Title("Vincular dispositivo")
                ProgressView(name.map { "Conectando con \($0)…" } ?? "Conectando…")
                cancelButton
            case .comparingCode(let code, let name):
                compare(code: code, peerName: name)
            case .approvingPeer(let name, let platform):
                approve(peerName: name, platform: platform)
            case .awaitingPeer(let name):
                Title("Vincular \(name)")
                ProgressView("Esperando la confirmación en \(name)…")
                Text(SyncText.pairingIsSafe).foregroundStyle(.secondary)
                cancelButton
            }
            if config.e2e { e2eHook }
        }
        // Leaving the pairing screen ends a pairing in progress: its approval is asked only here, so the other device
        // would otherwise wait at «Esperando la confirmación…» until the window closed (fix round 3).
        .onDisappear { if SyncText.pairingInProgress(state.pairing) { perform(.cancelPairing) } }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Vincular dispositivo")
            Text("Abrí «Mis dispositivos → Vincular dispositivo» en \(config.appName) en el otro dispositivo. Conectá ambos a la misma red o al punto de acceso de tu teléfono.")
            if case .failed(let error) = state.pairing {
                NoticeView(text: error.message, warning: true).accessibilityIdentifier(SyncAccessibilityID.pairMessage)
            }
            if let scanError {
                NoticeView(text: scanError, warning: true).accessibilityIdentifier(SyncAccessibilityID.pairMessage)
            }
            VStack(alignment: .leading, spacing: 10) {
                Button { perform(.startPairing(.showQR)) } label: {
                    Label("Mostrar código QR", systemImage: "qrcode")
                }
                .accessibilityIdentifier(SyncAccessibilityID.pairShowQR)
                if config.canScan {
                    Button { scanError = nil; scanning = true } label: {
                        Label("Escanear código QR", systemImage: "qrcode.viewfinder")
                    }
                    .accessibilityIdentifier(SyncAccessibilityID.pairScan)
                }
                if config.codePairing {
                    Button { perform(.startPairing(.code)) } label: {
                        Label("Comparar código de verificación", systemImage: "number")
                    }
                    .accessibilityIdentifier(SyncAccessibilityID.pairCode)
                }
            }
            .buttonStyle(.bordered)
            Text(SyncText.pairingIsSafe).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func qr(text: String, expiresAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Escaneá este código")
            Text("Escaneá el código con \(config.appName) en el otro dispositivo, desde «Vincular dispositivo → Escanear código QR».")
            Group {
                if let image = SyncQRImage.cgImage(for: text) {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                } else {
                    Image(systemName: "qrcode").resizable().scaledToFit()
                }
            }
            .frame(width: 220, height: 220)
            .padding(12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Código QR de vinculación")
            .accessibilityValue(config.e2e ? text : "")
            .accessibilityIdentifier(SyncAccessibilityID.pairQR)
            if config.e2e {
                // Test-environment substitute (Debug, MOCHILA_SYNC_E2E=1): the payload for the harness to read.
                Text(verbatim: text)
                    .font(.system(size: 1))
                    .lineLimit(1)
                    .frame(width: 1, height: 1)
                    .opacity(0.02)
                    .accessibilityLabel(Text(verbatim: text))
                    .accessibilityValue(Text(verbatim: text))
                    .accessibilityIdentifier(SyncAccessibilityID.e2eQRPayload)
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(SyncText.expiry(remaining: expiresAt.timeIntervalSince(config.now())))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(SyncAccessibilityID.pairExpiry)
            }
            if config.codePairing { Text(SyncText.qrForMac).font(.callout).foregroundStyle(.secondary) }
            Text(SyncText.pairingIsSafe).font(.callout).foregroundStyle(.secondary)
            cancelButton
        }
    }

    /// Each screen approves the other device before it is trusted (RFC «Connection lifecycle» 3).
    private func approve(peerName: String, platform: SyncPlatform) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("¿Vincular \(peerName)?")
            Text(SyncText.pairingRequest(peerName, platform: platform))
            Text(SyncText.pairingIsSafe).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Rechazar") { perform(.confirmCode(false)) }
                    .accessibilityIdentifier(SyncAccessibilityID.pairReject)
                Button("Vincular") { perform(.confirmCode(true)) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(SyncAccessibilityID.pairAccept)
            }
        }
    }

    private func compare(code: SyncSASCode, peerName: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Vincular \(peerName)")
            Text("Comprobá que los códigos coincidan en ambos dispositivos.")
            VStack(spacing: 6) {
                Text("Código de verificación").font(.caption).foregroundStyle(.secondary)
                Text(code.description)
                    // Scales with Dynamic Type (a fixed point size did not).
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .accessibilityLabel(code.digits.map(String.init).joined(separator: " "))
                    // Read once: the value is for the e2e harness only.
                    .accessibilityValue(config.e2e ? code.digits : "")
                    .accessibilityIdentifier(SyncAccessibilityID.pairCodeValue)
                Text("Tenés dos minutos para confirmar.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            Text(SyncText.pairingIsSafe).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("No coinciden") { perform(.confirmCode(false)) }
                    .accessibilityIdentifier(SyncAccessibilityID.pairReject)
                Button("Los códigos coinciden") { perform(.confirmCode(true)) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(SyncAccessibilityID.pairAccept)
            }
        }
    }

    @ViewBuilder private var scanner: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Escanear código QR")
            #if os(iOS)
            SyncQRScanner { text in
                scanning = false
                submit(text)
            }
            .frame(maxWidth: .infinity, minHeight: 280, maxHeight: 360)
            .accessibilityIdentifier(SyncAccessibilityID.pairScanner)
            #endif
            Text(config.codePairing ? "Si la cámara no está disponible, usá «Comparar código de verificación»."
                 : "Si la cámara no está disponible, mostrá el código QR en este dispositivo y escanealo desde el otro.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Cancelar") {
                scanning = false
                if state.pairing != .idle { perform(.cancelPairing) }
            }
            .accessibilityIdentifier(SyncAccessibilityID.pairCancel)
        }
    }

    private var cancelButton: some View {
        Button("Cancelar") { perform(.cancelPairing) }
            .accessibilityIdentifier(SyncAccessibilityID.pairCancel)
    }

    /// Test-environment substitute for the camera (Debug, MOCHILA_SYNC_E2E=1): a typed QR payload.
    private var e2eHook: some View {
        HStack {
            // Typed by XCUITest: no autocorrection, capitalization or smart punctuation may change the payload (a
            // suggestion accepted mid-URI or «--» turned into a dash breaks exp or ch). The URL keyboard turns smart
            // dashes and quotes off.
            TextField("QR escaneado (prueba)", text: $e2ePayload)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .accessibilityIdentifier(SyncAccessibilityID.e2eQRInput)
            Button("Usar") { submit(e2ePayload) }
                .accessibilityIdentifier(SyncAccessibilityID.e2eQRSubmit)
        }
        .font(.caption)
    }

    private func submit(_ text: String) {
        do {
            let payload = try SyncPairingURI.decode(text.trimmingCharacters(in: .whitespacesAndNewlines), app: config.app)
            scanError = nil
            perform(.startPairing(.scannedQR(payload)))
        } catch {
            scanError = "Ese código QR no es de \(config.appName). Abrí «Vincular dispositivo» en \(config.appName) en el otro dispositivo."
        }
    }
}

// MARK: Qué sincronizar

struct SelectionView: View {
    let service: any SyncService
    let device: SyncDeviceSummary
    let config: SyncUIConfig
    @Binding var route: SyncRoute
    /// Shown on the page the selection routes to (a notice set with the route change would be cleared by it).
    @Binding var carriedNotice: String?
    @State private var confirming = false
    /// The pair's active grant: narrowing it needs no remote approval; anything beyond it does.
    private var granted: Set<WireUUID> { Set(device.scope.map(\.id)) }

    private var proposal: SyncProposalState? { service.state.proposals.first { $0.peer == device.pin } }
    /// This device waits for the peer to choose (it was the pairing initiator): no draft of its own.
    private var awaiting: Bool { service.state.awaitingProposal.contains(device.pin) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let p = proposal {
                if p.approvedRemotely && !p.approvedLocally { approval(p) } else { content(p) }
            } else if awaiting {
                waiting
            } else {
                Title("Qué sincronizar")
                ProgressView()
            }
        }
        .task(id: device.pin) {
            if proposal == nil && !awaiting { await service.perform(.editSelection(peer: device.pin)) }
        }
        .sheet(isPresented: $confirming) {
            if let p = proposal {
                ConfirmSheet(title: "Confirmar en \(device.name)",
                             message: SyncText.confirmMessage(p, folderDetail: config.folderDetail),
                             confirm: "Aprobar", confirmID: SyncAccessibilityID.confirmApprove,
                             cancelID: SyncAccessibilityID.confirmCancel,
                             onCancel: { confirming = false },
                             onConfirm: { confirming = false; approve() })
            }
        }
    }

    /// «Esperando a que … elija qué sincronizar»: the other device proposes; this one approves what it receives.
    private var waiting: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title(SyncText.awaitingTitle(device.name))
            Text(SyncText.awaitingDetail(device.name, appName: config.appName))
            ProgressView().controlSize(.small)
            HStack {
                Button("Volver") { route = .status(device.pin.string) }
                    .accessibilityIdentifier(SyncAccessibilityID.selectionAwaitingBack)
                Spacer()
                Button(SyncText.chooseHere) {
                    let pin = device.pin
                    Task { @MainActor in await service.perform(.editSelection(peer: pin)) }
                }
                .accessibilityIdentifier(SyncAccessibilityID.selectionAwaitingChoose)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SyncAccessibilityID.selectionAwaiting)
    }

    /// The peer's proposal, read-only: the exact items with their sizes, both devices' space, «Rechazar» / «Aprobar».
    /// The screen itself is the confirmation of the exact selection (no second sheet).
    @ViewBuilder private func approval(_ p: SyncProposalState) -> some View {
        let items = p.incoming + p.outgoing
        Title(SyncText.approvalTitle(device.name))
        Text(SyncText.approvalDetail(device.name))
        VStack(alignment: .leading, spacing: 4) {
            if !p.incoming.isEmpty, !p.outgoing.isEmpty { Text("Recibir de \(device.name)").font(.headline) }
            ForEach(SyncSelectionLogic.ordered(p.incoming), id: \.item.id) { readOnly($0.item).padding(.leading, Double($0.depth) * 24) }
            if !p.outgoing.isEmpty {
                Text("Enviar a \(device.name)").font(.headline)
                ForEach(SyncSelectionLogic.ordered(p.outgoing), id: \.item.id) { readOnly($0.item).padding(.leading, Double($0.depth) * 24) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SyncAccessibilityID.selectionApproval)
        if !p.duplicates.isEmpty { duplicates(p) }
        capacity(p, approving: true)
        HStack {
            Button("Rechazar") { cancel() }
                .accessibilityIdentifier(SyncAccessibilityID.selectionCancel)
            Spacer()
            Group {
                if items.contains(where: \.selected) && !p.canApprove {
                    Button("Sin espacio") {}.disabled(true)
                } else {
                    Button("Aprobar") { approve() }
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(SyncAccessibilityID.selectionPrimary)
        }
    }

    private func readOnly(_ item: SyncSelectionItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.kind == .library ? "books.vertical" : item.kind == .folder ? "folder" : "doc")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.kind == .library ? SyncText.libraryTitle : item.title)
                Text(detail(item)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.kind == .library ? SyncText.libraryTitle : item.title), \(detail(item))")
        // Same identifier and value as an editable row, so tests read the exact selection the same way.
        .accessibilityValue(item.selected ? SyncAccessibilityID.checkedValue : SyncAccessibilityID.uncheckedValue)
        // macOS does not expose the value of this non-interactive row: the selected trait carries the same state.
        .accessibilityAddTraits(item.selected ? .isSelected : [])
        .accessibilityIdentifier(SyncAccessibilityID.selectionItem(item.id.string))
    }

    @ViewBuilder private func content(_ p: SyncProposalState) -> some View {
        let items = p.incoming + p.outgoing
        let anySelected = items.contains(where: \.selected)
        let blocked = anySelected && !p.canApprove
        let expands = SyncSelectionLogic.needsReview(p, granted: granted)
        // `approvedLocally` on a draft: this device already approved the peer's proposal and only a round is missing.
        // Saving again would stack a new proposal on the approved one, so the primary button is off (as on Android).
        let approvedHere = p.approvedLocally && !p.approvedRemotely
        Title("Qué sincronizar")
        Text("Ambos dispositivos podrán editar, restaurar y eliminar lo seleccionado. Quitar el acceso conserva las copias locales.")
        if approvedHere {
            NoticeView(text: SyncText.approvedHereNotice(device.name))
                .accessibilityIdentifier(SyncAccessibilityID.selectionWaiting)
        }
        if !p.incoming.isEmpty {
            section(p.outgoing.isEmpty ? nil : "Recibir de \(device.name)", items: p.incoming, incoming: true, peer: p.peer)
        }
        if !p.outgoing.isEmpty {
            section("Enviar a \(device.name)", items: p.outgoing, incoming: false, peer: p.peer)
        }
        if !p.duplicates.isEmpty { duplicates(p) }
        capacity(p)
        HStack {
            Button("Cancelar") { cancel() }
                .accessibilityIdentifier(SyncAccessibilityID.selectionCancel)
            Spacer()
            Group {
                if blocked {
                    Button("Sin espacio") {}.disabled(true)
                } else if approvedHere {
                    Button("Guardar") {}.disabled(true)
                } else if !anySelected {
                    Button("Guardar sin sincronizar") { saveEmpty() }
                } else if expands {
                    Button("Revisar acceso") { confirming = true }
                } else {
                    Button("Guardar") { approve() }
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(SyncAccessibilityID.selectionPrimary)
        }
    }

    @ViewBuilder
    private func section(_ header: String?, items: [SyncSelectionItem], incoming: Bool, peer: SHA256Hex) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let header { Text(header).font(.headline) }
            if incoming, !items.contains(where: { $0.kind == .library }), items.count > 1 {
                // Selects every item offered now; only a library root covers future content.
                check(title: "Seleccionar todo", detail: "Todo lo que ofrece ahora \(device.name)",
                      symbol: "books.vertical", on: SyncSelectionLogic.allSelected(items),
                      id: SyncAccessibilityID.selectionAll) {
                    toggle(SyncSelectionLogic.togglesForAll(items), incoming: incoming, peer: peer)
                }
            }
            ForEach(SyncSelectionLogic.ordered(items), id: \.item.id) { entry in
                let item = entry.item
                check(title: item.kind == .library ? SyncText.libraryTitle : item.title, detail: detail(item),
                      symbol: item.kind == .library ? "books.vertical" : item.kind == .folder ? "folder" : "doc",
                      on: item.selected, id: SyncAccessibilityID.selectionItem(item.id.string)) {
                    toggle(SyncSelectionLogic.toggles(for: item.id, in: items), incoming: incoming, peer: peer)
                }
                .padding(.leading, Double(entry.depth) * 24)
            }
        }
    }

    /// PRD «Existing libraries»: look-alikes are previewed before approving and stay separate unless linked.
    private func duplicates(_ p: SyncProposalState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SyncText.duplicatesTitle).font(.headline).accessibilityAddTraits(.isHeader)
            Text(SyncText.duplicatesIntro).font(.callout).foregroundStyle(.secondary)
            ForEach(p.duplicates, id: \.remote) { c in
                let linked = p.linked.contains(c.remote)
                VStack(alignment: .leading, spacing: 4) {
                    Text(SyncText.duplicate(c, peerName: device.name))
                    Picker(SyncText.duplicate(c, peerName: device.name), selection: Binding(
                        get: { linked },
                        set: { link in
                            let pin = device.pin
                            Task { @MainActor in await service.perform(.setDuplicateLink(peer: pin, remote: c.remote, link: link)) }
                        })) {
                        Text(SyncText.keepSeparate).tag(false)
                            .accessibilityIdentifier(SyncAccessibilityID.selectionDuplicateSeparate(c.remote.string))
                        Text(SyncText.link).tag(true)
                            .accessibilityIdentifier(SyncAccessibilityID.selectionDuplicateLink(c.remote.string))
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(SyncText.duplicateOutcome(linked: linked)).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(SyncAccessibilityID.selectionDuplicate(c.remote.string))
            }
        }
    }

    private func detail(_ item: SyncSelectionItem) -> String {
        switch item.kind {
        case .library: SyncText.libraryDetail
        case .folder: config.folderDetail
        case .document: SyncText.documentMegabytes(item.bytes)
        }
    }

    private func check(title: String, detail: String, symbol: String, on: Bool, id: String,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Color.accentColor : .secondary)
                Image(systemName: symbol).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityValue(on ? SyncAccessibilityID.checkedValue : SyncAccessibilityID.uncheckedValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }

    /// `approving`: the read-only approval of the peer's selection, which this side cannot reduce.
    @ViewBuilder private func capacity(_ p: SyncProposalState, approving: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let local = p.local {
                capacityLine(local, name: config.thisDeviceName, id: SyncAccessibilityID.selectionCapacityLocal)
            }
            if let remote = p.remote {
                capacityLine(remote, name: device.name, id: SyncAccessibilityID.selectionCapacityRemote)
            }
            ForEach([p.local, p.remote].compactMap { $0 }.compactMap { c -> String? in
                var named = c
                named.deviceName = c.deviceName == "Este dispositivo" ? config.thisDeviceName : c.deviceName
                return SyncText.deficit(named, proposer: approving ? device.name : nil)
            }, id: \.self) { text in
                Text(text).bold().foregroundStyle(.red)
                    .accessibilityIdentifier(SyncAccessibilityID.selectionDeficit)
            }
            Text("El espacio necesario incluye archivos temporales.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
    }

    private func capacityLine(_ c: SyncCapacitySummary, name: String, id: String) -> some View {
        var named = c
        named.deviceName = c.deviceName == "Este dispositivo" ? name : c.deviceName
        let text = SyncText.capacity(named)
        return Text(text)
            .accessibilityLabel(text)
            .accessibilityIdentifier(id)
    }

    private func toggle(_ ids: [WireUUID], incoming: Bool, peer: SHA256Hex) {
        Task { @MainActor in
            for id in ids { await service.perform(.toggleSelection(peer: peer, item: id, incoming: incoming)) }
        }
    }

    private func approve() {
        let pin = device.pin
        Task { @MainActor in
            await service.perform(.approveSelection(peer: pin))
            if !service.state.proposals.contains(where: { $0.peer == pin }) { route = .status(pin.string) }
        }
    }

    /// Nothing selected: revoke without remote approval and keep local copies.
    private func saveEmpty() {
        let pin = device.pin
        Task { @MainActor in
            await service.perform(.revokeAll(peer: pin))
            await service.perform(.cancelSelection(peer: pin))
            carriedNotice = granted.isEmpty ? SyncText.emptyScopeNewPair(device.name) : SyncText.emptyScope
            route = .status(pin.string)
        }
    }

    private func cancel() {
        let pin = device.pin
        Task { @MainActor in
            await service.perform(.cancelSelection(peer: pin))
            route = .status(pin.string)
        }
    }
}

// MARK: Status

struct StatusView: View {
    let service: any SyncService
    let state: SyncServiceState
    let device: SyncDeviceSummary
    let config: SyncUIConfig
    @Binding var route: SyncRoute
    @Binding var notice: String?
    let perform: (SyncServiceAction) -> Void
    @State private var forgetting = false

    var body: some View {
        let d = device
        let syncing: (Int, Int)? = { if case .syncing(let b, let t) = d.status { return (b, t) }; return nil }()
        VStack(alignment: .leading, spacing: 14) {
            Text(SyncText.statusTitle(d, paused: state.paused))
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(SyncAccessibilityID.statusTitle)
            if case .unreachable = d.status {
                Text(SyncText.statusDetail(d, now: config.now()))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(SyncAccessibilityID.statusDetail)
                OfflineView(state: state, device: d, config: config) {
                    perform(.startPairing(.showQR))
                    route = .pairing
                }
            } else if case .error(let e) = d.status, e.code == .unsupportedType {
                UpdateNeededView(device: d, error: e, config: config)
            } else {
                Text(state.awaitingProposal.contains(d.pin) && d.status == .noSelection
                     ? SyncText.awaitingTitle(d.name) + "."
                     : SyncText.statusDetail(d, now: config.now(), noun: config.documentNoun))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(SyncAccessibilityID.statusDetail)
            }
            ForEach(state.reviews.filter { $0.peer.map { $0 == d.pin } ?? ($0.peerName == d.name) }) { r in
                ReviewRow(review: r) { route = .review(r.id.string) }
            }
            if let (bytes, total) = syncing {
                ProgressView(value: Double(bytes), total: Double(max(total, 1))) {
                    Text(SyncText.progress(bytes: bytes, of: total)).font(.caption)
                }
                .accessibilityIdentifier(SyncAccessibilityID.statusProgress)
            }
            if state.awaitingProposal.contains(d.pin), !state.proposals.contains(where: { $0.peer == d.pin }) {
                HStack(alignment: .top) {
                    NoticeView(text: SyncText.awaitingTitle(d.name) + ".")
                    Button(SyncText.chooseHere) {
                        perform(.editSelection(peer: d.pin))
                        route = .selection(d.pin.string)
                    }
                    .accessibilityIdentifier(SyncAccessibilityID.selectionAwaitingChoose)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(SyncAccessibilityID.selectionAwaiting)
            }
            if let p = state.proposals.first(where: { $0.peer == d.pin }) {
                // A proposal from the peer waits for this screen's approval of the exact selection.
                let fromPeer = p.approvedRemotely && !p.approvedLocally
                HStack(alignment: .top) {
                    NoticeView(text: fromPeer
                               ? "\(d.name) propone sincronizar: \(SyncText.scope(p.incoming + p.outgoing, folderDetail: config.folderDetail)). Revisá y aprobá la misma selección."
                               : "Tenés una selección sin guardar para \(d.name).")
                    Button(fromPeer ? "Revisar" : "Continuar") { route = .selection(d.pin.string) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(SyncAccessibilityID.statusProposal)
                }
            }
            // While the offer waits, the status names what was offered (prototype: the selected items), not «Sin acceso».
            let offered = d.scope.isEmpty && !d.proposed.isEmpty
            InfoRow(symbol: "folder", title: "Contenido sincronizado",
                    detail: offered ? "\(SyncText.scopeName(d.proposed)) · esperando aprobación" : SyncText.scopeName(d.scope),
                    id: SyncAccessibilityID.statusScope) {
                if syncing == nil {
                    Button("Editar") { route = .selection(d.pin.string) }
                        .syncRowAction()
                        .accessibilityIdentifier(SyncAccessibilityID.statusEdit)
                }
            }
            if offered {
                ForEach(d.proposed) { item in
                    InfoRow(symbol: item.kind == .document ? "doc" : "folder", title: item.title, detail: "Esperando aprobación") {
                        Image(systemName: "clock").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
            } else {
                ForEach(d.synchronized) { line in
                    InfoRow(symbol: "doc", title: line.title,
                            detail: line.inReview ? SyncStateText.reviewTitle
                                : line.pending || syncing != nil ? "Cambios pendientes" : "Al día") {
                        Image(systemName: line.inReview ? "rectangle.on.rectangle"
                              : line.pending || syncing != nil ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
            }
            if syncing == nil {
                InfoRow(symbol: "arrow.triangle.2.circlepath", title: "Sincronización automática",
                        detail: state.paused ? "En pausa" : "Con ambas apps abiertas",
                        id: SyncAccessibilityID.statusAutomatic) {
                    Button(state.paused ? "Reanudar" : "Pausar") { perform(.setPaused(!state.paused)) }
                        .syncRowAction()
                        .accessibilityIdentifier(SyncAccessibilityID.statusPause)
                }
            }
            HStack {
                if syncing != nil {
                    Button("Cancelar") {
                        perform(.cancelSync(peer: d.pin))
                        notice = "Transferencia cancelada. Cambios pendientes para el próximo intento."
                    }
                    .accessibilityIdentifier(SyncAccessibilityID.statusCancel)
                } else {
                    Button("Olvidar dispositivo") { forgetting = true }
                        .accessibilityIdentifier(SyncAccessibilityID.statusForget)
                    Spacer()
                    if needsRetry(d) {
                        Button(SyncStateText.retry) { retry(d) }
                            .accessibilityIdentifier(SyncAccessibilityID.statusRetry)
                    }
                    if d.documents > 0 || !d.scope.isEmpty {
                        Button("Sincronizar ahora") {
                            perform(.syncNow(peer: d.pin))
                            notice = state.paused ? "Sincronización manual con \(d.name). La pausa sigue activa." : nil
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(SyncAccessibilityID.statusSyncNow)
                    } else if d.proposed.isEmpty && !state.awaitingProposal.contains(d.pin) {
                        Button("Elegir contenido") { route = .selection(d.pin.string) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier(SyncAccessibilityID.statusChoose)
                    }
                }
            }
        }
        .onChange(of: d.status) { old, new in
            if let done = SyncText.completion(from: old, to: new) { notice = done }
        }
        .sheet(isPresented: $forgetting) {
            ConfirmSheet(title: "¿Olvidar \(d.name)?",
                         message: "Se revocará el acceso. Las copias locales seguirán disponibles.",
                         confirm: "Olvidar", destructive: true,
                         confirmID: SyncAccessibilityID.forgetConfirm, cancelID: SyncAccessibilityID.forgetCancel,
                         onCancel: { forgetting = false },
                         onConfirm: {
                             forgetting = false
                             perform(.forget(peer: d.pin))
                             route = .pairing
                         })
        }
    }

    private func needsRetry(_ d: SyncDeviceSummary) -> Bool {
        switch d.status {
        case .unreachable: true
        case .error(let e): e.code == .unsupportedType
        default: false
        }
    }

    /// «Reintentar»: one round with the peer; says so when the problem is still there.
    private func retry(_ d: SyncDeviceSummary) {
        let pin = d.pin
        Task { @MainActor in
            await service.perform(.syncNow(peer: pin))
            guard let now = service.state.devices.first(where: { $0.pin == pin }) else { return }
            switch now.status {
            case .unreachable: notice = SyncStateText.stillUnreachable(peerName: now.name)
            case .error(let e) where e.code == .unsupportedType:
                notice = SyncStateText.stillNeedsUpdate(peerName: now.name)
            default: notice = nil
            }
        }
    }
}
