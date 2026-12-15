import AppKit
import LecturasCore
import LibretaCore
import SwiftUI

/// Lecturas for macOS: one window with the library (Focus / Cuadrícula / search) or the reader. Local only: no
/// network, no accounts (docs/SPEC.md).
@main
struct LecturasApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var holder = AppHolder.shared

    var body: some Scene {
        Window("Lecturas", id: "main") {
            Group {
                if let app = holder.app {
                    RootView(app: app, focusSearchRequest: $holder.focusSearchRequest)
                        .onAppear { holder.didAppear() }
                        #if DEBUG
                        .task { await SemanticService.smokeTestIfRequested() }
                        #endif
                } else {
                    LoadErrorView(message: holder.loadError ?? "")
                }
            }
            .frame(minWidth: 900, minHeight: 600)
            .preferredColorScheme(AppHolder.forcedColorScheme)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands { LecturasCommands(holder: holder) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppEnvironment.isTestMode { NSApp.activate(ignoringOtherApps: true) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { AppHolder.shared.open(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillResignActive(_ notification: Notification) {
        MainActor.assumeIsolated { AppHolder.shared.app?.willResignActive() }
    }

    func applicationDidHide(_ notification: Notification) {
        MainActor.assumeIsolated { AppHolder.shared.app?.libraryModel.purgeDeleted() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppHolder.shared.app?.willTerminate() }
    }
}
