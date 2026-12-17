import AppKit
import LienzoCore
import SwiftUI

/// Opens the library once per process. Shared by the SwiftUI scene and the app delegate (deep
/// links can arrive before the window exists).
@MainActor
final class AppBootstrap {
    static let shared = AppBootstrap()

    let model: AppModel?
    let errorMessage: String?
    private var started = false
    private var pendingURLs: [URL] = []

    private init() {
        do {
            let store = try LibraryModel.openStore()
            model = AppModel(library: LibraryModel(store: store))
            errorMessage = nil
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
        urls.forEach(model.handleIncomingURL)
    }

    func open(_ urls: [URL]) {
        guard started, let model else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        urls.forEach(model.handleIncomingURL)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppBootstrap.shared.start() }
        DebugSnapshot.scheduleIfRequested()
    }

    /// `lienzo://b/<board>[#<item>]` deep links (URL scheme registered in Info.plist).
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { AppBootstrap.shared.open(urls) }
    }

    /// Sync lifecycle (RFC «Consent and lifecycle»): discovery and sessions only while the app is active.
    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated { AppBootstrap.shared.model?.sync?.appDidBecomeActive() }
    }

    func applicationWillResignActive(_ notification: Notification) {
        MainActor.assumeIsolated { AppBootstrap.shared.model?.sync?.appWillResignActive() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let model = AppBootstrap.shared.model else { return }
            model.commitEditing()
            model.commitLabelEditing()
            model.flushNudge()
            model.library.stop()
        }
    }
}

@main
struct LienzoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let bootstrap = AppBootstrap.shared

    var body: some Scene {
        Window("Lienzo", id: "main") {
            if let model = bootstrap.model {
                ContentView()
                    .environment(model)
            } else {
                LibraryErrorView(message: bootstrap.errorMessage ?? "Error desconocido")
            }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            if let model = bootstrap.model {
                LienzoCommands(app: model)
            }
        }
    }
}

/// Shown when the library cannot be opened.
struct LibraryErrorView: View {
    let message: String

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
            Text(LibraryLocation.resolve(home: UserDefaults.standard.string(forKey: "LIENZO_HOME")).path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(40)
        .frame(minWidth: 520, minHeight: 320)
    }
}
