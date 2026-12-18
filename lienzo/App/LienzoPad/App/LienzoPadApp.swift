import LienzoCore
import SwiftUI
import UIKit

/// Opens the library once per process and routes incoming URLs (`lienzo://` deep links, `.lienzo`
/// files opened from Files / AirDrop / the share sheet) to the model.
@MainActor
final class PadBootstrap {
    static let shared = PadBootstrap()

    let model: AppModel?
    let errorMessage: String?
    let location: LibraryLocation
    private var started = false
    private var pendingURLs: [URL] = []

    private init() {
        AppModel.removeStaleTemporaryFiles()
        location = PadLibrary.appLocation()
        do {
            let store = try LienzoStore(location: location)
            let model = AppModel(library: LibraryModel(store: store))
            model.cardTapInterceptor = { [weak model] id in model?.handleTouchModeTap(id) ?? false }
            // The Share Extension preselects the board open in the app.
            model.onRememberCurrentBoard = { PadLibrary.recordOpenBoard($0) }
            // Link previews the Share Extension could not finish are completed by the app.
            model.previewQueue = LinkPreviewQueue(defaults: PadLibrary.sharedDefaults)
            self.model = model
            errorMessage = nil
            PadLibrary.recordOpenedLibrary(location)
        } catch {
            model = nil
            errorMessage = UserFacingError.message(for: error)
        }
    }

    func start() {
        guard !started, let model else { return }
        started = true
        model.start()
        let urls = pendingURLs
        pendingURLs.removeAll()
        urls.forEach(handle)
    }

    func open(_ urls: [URL]) {
        guard started else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        urls.forEach(handle)
    }

    private func handle(_ url: URL) {
        guard let model else { return }
        if url.isFileURL {
            // Files from other apps may be security-scoped (or in the Inbox): a copy is imported,
            // then the copy and the Inbox file are deleted.
            Task { await model.openIncomingFile(url) }
        } else {
            model.handleIncomingURL(url)
        }
    }

    /// Saves editors and pending nudges (the app may be suspended or killed in the background).
    func saveTransientState() {
        guard let model else { return }
        model.commitEditing()
        model.commitLabelEditing()
        model.flushNudge()
    }
}

@main
struct LienzoPadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let bootstrap = PadBootstrap.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if let model = bootstrap.model {
                    PadContentView()
                        .environment(model)
                        .onAppear { bootstrap.start() }
                } else {
                    PadLibraryErrorView(message: bootstrap.errorMessage ?? "Error desconocido", path: bootstrap.location.path)
                }
            }
            .onOpenURL { bootstrap.open([$0]) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { bootstrap.saveTransientState() }
            if phase == .active { bootstrap.model?.library.checkForExternalChanges() }
        }
        // Sync lifecycle (RFC «Consent and lifecycle»): discovery and sessions only in the foreground, from launch on.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { bootstrap.model?.sync?.appDidBecomeActive() } else { bootstrap.model?.sync?.appWillResignActive() }
        }
        .commands {
            if let model = bootstrap.model {
                PadCommands(app: model)
            }
        }
    }
}

/// Shown when the library cannot be opened.
struct PadLibraryErrorView: View {
    let message: String
    let path: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text("No se pudo abrir la biblioteca de Lienzo")
                .font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Text(path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(40)
    }
}
