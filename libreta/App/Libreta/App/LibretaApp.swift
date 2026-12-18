import AppKit
import LibretaCore
import SwiftUI

/// Libreta for macOS: one window showing the library or the open notebook. No accounts and no internet; the local
/// network only for personal sync, after consent (docs/SPEC.md «Network policy for personal sync»).
@main
struct LibretaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppDelegate.shared
    @AppStorage(AppearancePreference.defaultsKey) private var appearance = AppearancePreference.system.rawValue

    var body: some Scene {
        Window("Libreta", id: "main") {
            RootView(app: app)
                .frame(minWidth: 860, minHeight: 560)
                .preferredColorScheme(AppearancePreference(rawValue: appearance)?.colorScheme)
                .onAppear {
                    app.flushPendingOpens()
                    // UI tests and perf runs may start inside a notebook (`LIBRETA_UI_TEST_NOTEBOOK=<id>`).
                    if AppModel.isUITesting, let id = ProcessInfo.processInfo.environment["LIBRETA_UI_TEST_NOTEBOOK"], !id.isEmpty {
                        app.openNotebook(id)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands { LibretaCommands(app: app, appearance: $appearance) }
    }
}

/// Library or editor.
struct RootView: View {
    let app: AppModel

    var body: some View {
        Group {
            if let error = app.loadError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 40)).foregroundStyle(Theme.danger)
                    Text("No se pudo abrir la biblioteca").font(.title2.weight(.semibold))
                    Text(error).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).frame(maxWidth: 480)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier(AccessibilityID.errorBanner)
            } else if let editor = app.editor {
                EditorScreen(model: editor, app: app)
                    // Keyed on the editor instance, not the notebook id: reopening the notebook that is on screen (a
                    // package from Lecturas arriving while it is open) builds a fresh canvas that opens at the page
                    // `openNotebook` chose, exactly like a cold open.
                    .id(ObjectIdentifier(editor))
            } else if let library = app.library {
                LibraryScreen(library: library, app: app)
            }
        }
        .overlay(alignment: .bottom) {
            BannerView(message: Binding(get: { app.message }, set: { app.message = $0 })).padding(.bottom, 24)
        }
        .overlay(alignment: .bottom) { ExportProgressBanner(activity: app.exportActivity).padding(.bottom, 100) }
        .animation(.easeInOut(duration: 0.2), value: app.exportActivity == nil)
        .ignoresSafeArea(.container, edges: .top)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let shared: AppModel = {
        let model = AppModel(sessionId: "mac")
        model.platform = MacPlatform()
        return model
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The network is used only by personal sync, after consent and while active (docs/SPEC.md «Network policy for
        // personal sync»): see the two hooks below.
        if AppModel.isUITesting { NSApp.activate(ignoringOtherApps: true) }
        DebugSnapshot.scheduleIfRequested()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { AppDelegate.shared.open(urls: urls) }
    }

    /// Personal sync browses, advertises, listens and exchanges only while the app is active (RFC «Consent and
    /// lifecycle»).
    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated { AppDelegate.shared.sync?.setActive(true) }
    }

    func applicationWillResignActive(_ notification: Notification) {
        MainActor.assumeIsolated { AppDelegate.shared.sync?.setActive(false) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppDelegate.shared.editor?.commitTextIfNeeded()
            PerfLog.flush()
        }
    }
}

/// Menu bar commands (docs/SPEC.md "Keyboard shortcuts").
struct LibretaCommands: Commands {
    let app: AppModel
    @Binding var appearance: String

    private var canvas: CanvasDocumentView? { CanvasDocumentView.current }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nueva libreta…") {
                if app.editor != nil { app.closeEditor() }
                DispatchQueue.main.async { NotificationCenter.default.post(name: .libretaNewNotebook, object: nil) }
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("Nueva carpeta…") {
                if app.editor != nil { app.closeEditor() }
                DispatchQueue.main.async { NotificationCenter.default.post(name: .libretaNewFolder, object: nil) }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Importar PDF o .libreta…") {
                if app.editor != nil { app.closeEditor() }
                DispatchQueue.main.async { NotificationCenter.default.post(name: .libretaImport, object: nil) }
            }
            .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("Volver a la biblioteca") { app.closeEditor() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(app.editor == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(app.editor?.undoLabel ?? "Deshacer") { routeUndo(redo: false) }
                .keyboardShortcut("z", modifiers: .command)
            Button(app.editor?.redoLabel ?? "Rehacer") { routeUndo(redo: true) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Button("Duplicar") { app.editor?.duplicateSelection() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(app.editor?.selection == nil)
            Divider()
            Button("Buscar en la libreta…") {
                NotificationCenter.default.post(name: .libretaShowEditorSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(app.editor == nil)
        }
        CommandMenu("Libreta") {
            Button("Página anterior") { if let e = app.editor { e.goToPage(e.currentPageIndex - 1) } }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(app.editor == nil)
            Button("Página siguiente") { if let e = app.editor { e.goToPage(e.currentPageIndex + 1) } }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(app.editor == nil)
            Button("Añadir página") { app.editor?.addPage() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(app.editor == nil)
            Divider()
            Button("Mostrar u ocultar miniaturas") { app.editor?.thumbnailsVisible.toggle() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(app.editor == nil)
            Divider()
            Button("Exportar PDF…") { exportPDF() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(app.editor == nil)
        }
        CommandGroup(before: .toolbar) {
            Button("Acercar") { canvas?.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(app.editor == nil)
            Button("Acercar") { canvas?.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(app.editor == nil)
            Button("Alejar") { canvas?.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(app.editor == nil)
            Button("Tamaño real") { canvas?.actualSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(app.editor == nil)
            Button("Ajustar al ancho") { canvas?.fitWidth() }
                .keyboardShortcut("9", modifiers: .command)
                .disabled(app.editor == nil)
            Divider()
            Picker("Apariencia", selection: $appearance) {
                ForEach(AppearancePreference.allCases) { Text($0.displayName).tag($0.rawValue) }
            }
            Divider()
        }
    }

    /// ⌘Z goes to the text field being typed in (its own undo), otherwise to the notebook's history.
    private func routeUndo(redo: Bool) {
        if let responder = NSApp.keyWindow?.firstResponder as? NSTextView, let um = responder.undoManager,
           responder.isEditable {
            redo ? um.redo() : um.undo()
            return
        }
        guard let editor = app.editor else { return }
        redo ? editor.redo() : editor.undo()
    }

    private func exportPDF() {
        guard let editor = app.editor else { return }
        editor.commitTextIfNeeded()
        let name = LibraryModel.fileName(editor.notebook.title, ext: "pdf")
        Task { @MainActor in
            editor.message = await app.exportPDF(notebookId: editor.notebook.id, pageIds: nil, suggestedName: name) ?? editor.message
        }
    }
}
