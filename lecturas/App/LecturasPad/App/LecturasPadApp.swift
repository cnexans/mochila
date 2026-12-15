import LecturasCore
import LibretaCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lecturas for iPad: the shared library and reader (App/Shared) with the iPad's input (App/LecturasPad/Input: the
/// Pencil does what the tool says, the finger navigates, palm rejection, double tap / squeeze), document pickers and
/// the share sheet, open-in to Libreta, «Compartir → Lecturas» (PDF, EPUB, .lecturas), hardware keyboard shortcuts.
/// The provisioned debug beta also offers opt-in semantic analysis.
@main
struct LecturasPadApp: App {
    @StateObject private var holder = PadAppHolder()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let app = holder.app {
                    RootView(app: app, focusSearchRequest: $holder.focusSearchRequest)
                        .background(PencilInteractionHost(app: app).frame(width: 0, height: 0))
                        .modifier(PadKeyboard(app: app, holder: holder))
                        .onAppear { holder.didAppear() }
                        #if DEBUG
                        .task {
                            guard ProcessInfo.processInfo.environment["LECTURAS_SEMANTIC_SMOKE"] == "1" else { return }
                            let service = SemanticService()
                            let report = SemanticService.directory.appendingPathComponent("semantic-result.txt")
                            var status = "failed"
                            do {
                                try await service.prepare(["a":"Matrix algebra and linear transformations",
                                                           "b":"Álgebra lineal y matrices",
                                                           "c":"Pastelería y recetas de tortas",
                                                           "d":"Cake recipes and baking techniques"])
                                let result = try await service.analyze(2).assignments
                                if result.count == 4 && result["a"] == result["b"] &&
                                    result["c"] == result["d"] && result["a"] != result["d"] {
                                    status = "PASS " + Set(result.values).sorted().joined(separator: ", ")
                                }
                            } catch { status = error.localizedDescription }
                            try? status.write(to: report, atomically: true, encoding: .utf8)
                        }
                        #endif
                        .onOpenURL { holder.open([$0]) }
                } else {
                    PadLoadError(message: holder.loadError ?? "")
                }
            }
            .preferredColorScheme(PadAppHolder.forcedColorScheme)
        }
        .onChange(of: phase) { _, p in
            switch p {
            case .background:
                holder.app?.willResignActive()
                holder.app?.libraryModel.purgeDeleted()
            case .inactive:
                holder.app?.willResignActive()
            default: break
            }
        }
        .commands { PadCommands(holder: holder) }
    }
}

@MainActor
final class PadAppHolder: ObservableObject {
    @Published private(set) var app: AppModel?
    @Published private(set) var loadError: String?
    @Published var focusSearchRequest = 0
    private var pendingOpen: [URL] = []
    private var appeared = false

    /// `-LecturasAppearance dark|light` (UI tests and screenshots).
    static var forcedColorScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "LecturasAppearance") {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    init() {
        do {
            let library = try Library(location: AppEnvironment.location)
            app = try AppModel(library: library, services: PadPlatform(), launcher: PadLibretaLauncher())
        } catch {
            loadError = UserFacing.message(error)
        }
    }

    func didAppear() {
        guard let app, !appeared else { return }
        appeared = true
        app.libraryModel.startWatching()
        Self.cleanInbox()
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["LECTURAS_IMPORT_CACHE"],
           folder.range(of: "^Bridge-[0-9a-fA-F]+$", options: .regularExpression) != nil {
            UIApplication.shared.isIdleTimerDisabled = true
            app.libraryModel.importStagedArchives(folder) {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        #endif
        if !pendingOpen.isEmpty { open(pendingOpen); pendingOpen = [] }
        // UI tests and perf runs can start inside a book (`LECTURAS_UI_TEST_BOOK=<id>[@<page>]`).
        if let v = ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_BOOK"], !v.isEmpty {
            let parts = v.split(separator: "@")
            let page = parts.count > 1 ? Int(parts[1]) : nil
            app.openReader(String(parts[0]), at: page.map { .pdf(page: $0, y: nil) })
        }
        // perf: `LECTURAS_PERF_SWEEP=<n>` walks Focus n books forward and back, one animated step every 150 ms.
        if PerfLog.isEnabled, let n = ProcessInfo.processInfo.environment["LECTURAS_PERF_SWEEP"].flatMap(Int.init), n > 0 {
            let model = app.libraryModel
            for k in 0..<(2 * n) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(k) * 0.15) {
                    FocusCarousel.step(model, by: k < n ? 1 : -1)
                }
            }
        }
    }

    /// «Compartir → Lecturas», «Abrir en Lecturas» from Files: books are loaded, `.lecturas` imported. The system
    /// hands the app a copy (Documents/Inbox); the library makes its own, so the inbox is emptied at the next launch.
    func open(_ urls: [URL]) {
        guard let app else { pendingOpen += urls; return }
        if !app.libraryShown { app.closeReader() }
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        app.libraryModel.load(urls)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
    }

    static func cleanInbox() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? fm.removeItem(at: docs.appendingPathComponent("Inbox", isDirectory: true))
        let tmp = fm.temporaryDirectory
        for u in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        where u.lastPathComponent.hasPrefix("drop-") || u.lastPathComponent.hasPrefix("export-") {
            try? fm.removeItem(at: u)
        }
    }

    func requestSearch() {
        guard let app else { return }
        if let r = app.reader { r.showSearch = true } else { focusSearchRequest += 1 }
    }
}

struct PadLoadError: View {
    var message: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 40)).foregroundStyle(Theme.danger)
            Text("No se pudo abrir la biblioteca").font(AppFont.ui(20, .semibold))
            Text(message).foregroundStyle(Theme.text2).multilineTextAlignment(.center).frame(maxWidth: 480)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.ground)
    }
}

// MARK: Hardware keyboard

/// Menu commands of an iPad hardware keyboard (hold ⌘ to see them), as on the Mac.
struct PadCommands: Commands {
    @ObservedObject var holder: PadAppHolder
    private var app: AppModel? { holder.app }
    private var reader: ReaderModel? { holder.app?.reader }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Cargar libros…") {
                guard let app else { return }
                if !app.libraryShown { app.closeReader() }
                Task { app.libraryModel.load(await app.services.chooseBooks()) }
            }
            .keyboardShortcut("o", modifiers: .command)
            Button("Volver a la biblioteca") { app?.closeReader() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Deshacer") { routeUndo(redo: false) }.keyboardShortcut("z", modifiers: .command)
            Button("Rehacer") { routeUndo(redo: true) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Lector") {
            Button("Buscar…") { holder.requestSearch() }.keyboardShortcut("f", modifiers: .command)
            Button("Siguiente coincidencia") { reader?.nextHit() }.keyboardShortcut("g", modifiers: .command)
            Button("Coincidencia anterior") { reader?.previousHit() }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Ir a la página…") { reader?.showGoTo = true }.keyboardShortcut("l", modifiers: .command)
            Button("Marcar página") { reader?.toggleBookmark() }.keyboardShortcut("d", modifiers: .command)
            Button("Índice") { reader?.panelVisible.toggle() }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("Notas") { reader?.notes.toggle() }.keyboardShortcut("n", modifiers: [.command, .shift])
            ForEach(Array(ReaderTool.allCases.enumerated()), id: \.element) { i, tool in
                Button(tool.label) { if reader?.notes.calcoActive != true { reader?.tool = tool } }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Button("Acercar") { reader?.zoomIn() }.keyboardShortcut("+", modifiers: .command)
            Button("Alejar") { reader?.zoomOut() }.keyboardShortcut("-", modifiers: .command)
            Button("Tamaño ajustado") { reader?.actualSize() }.keyboardShortcut("0", modifiers: .command)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Ajustes…") { app?.showSettings = true }.keyboardShortcut(",", modifiers: .command)
        }
    }

    private func routeUndo(redo: Bool) {
        guard let reader else { return }
        if reader.notes.visible, reader.notes.lastInput == .sheet {
            redo ? reader.notes.redo() : reader.notes.undo()
        } else {
            redo ? reader.redo() : reader.undo()
        }
    }
}

/// Keys without ⌘: ←/→ and PgUp/PgDn turn pages (Focus: move the carousel), Space turns (held: Mano while held,
/// CA20), Esc closes what is open, Return opens the focused book's ficha.
struct PadKeyboard: ViewModifier {
    @ObservedObject var app: AppModel
    @ObservedObject var holder: PadAppHolder
    @FocusState private var focused: Bool
    @State private var space = SpaceKey()
    @State private var holdWork: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onChange(of: app.reader.map(ObjectIdentifier.init)) { _, _ in focused = true }
            .onKeyPress(phases: [.down, .repeat, .up]) { press in handle(press) }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        // Typing (a sticky note, the searches, a text box): every key is the text's (review round 2: Space turned the
        // page and keys were lost while writing a note).
        guard !TextInputFocus.isActive else { return .ignored }
        let now = ProcessInfo.processInfo.systemUptime
        if let reader = app.reader {
            switch press.key {
            case .space:
                switch press.phase {
                case .down:
                    _ = space.down(at: now)
                    holdWork?.cancel()
                    let w = DispatchWorkItem {
                        if space.still(at: ProcessInfo.processInfo.systemUptime + 0.01) == .startHand { reader.temporaryHand = true }
                    }
                    holdWork = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + SpaceKey.holdThreshold, execute: w)
                case .repeat:
                    if space.still(at: now) == .startHand { reader.temporaryHand = true }
                case .up:
                    holdWork?.cancel()
                    switch space.up(at: now) {
                    case .turn: press.modifiers.contains(.shift) ? reader.previous() : reader.next()
                    case .endHand: reader.temporaryHand = false
                    default: reader.temporaryHand = false
                    }
                default: break
                }
                return .handled
            case .leftArrow, .pageUp:
                guard press.phase != .up else { return .handled }
                reader.previous(); return .handled
            case .rightArrow, .pageDown:
                guard press.phase != .up else { return .handled }
                reader.next(); return .handled
            case .escape:
                guard press.phase == .down else { return .handled }
                if reader.openSticky != nil { reader.closeSticky() } else if reader.highlightMenu != nil { reader.highlightMenu = nil }
                else if reader.showSearch { reader.showSearch = false } else if reader.notes.visible { reader.notes.hide() }
                else if reader.panelVisible { reader.panelVisible = false } else if reader.chromeHidden { reader.chromeHidden = false }
                return .handled
            default:
                return .ignored
            }
        }
        guard press.phase != .up else { return .ignored }
        let lib = app.libraryModel
        guard lib.viewMode == .focus, lib.query.isEmpty, lib.ficha == nil else { return .ignored }
        switch press.key {
        case .leftArrow: FocusCarousel.step(lib, by: -1); return .handled
        case .rightArrow: FocusCarousel.step(lib, by: 1); return .handled
        case .return:
            if let b = lib.focusedBook { app.openReader(b.id) }
            return .handled
        default: return .ignored
        }
    }
}

/// Whether a text field or text view is the first responder (keys belong to it, not to the reader's shortcuts).
enum TextInputFocus {
    fileprivate static weak var found: UIResponder?

    static var isActive: Bool {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.lecturasCaptureFirstResponder), to: nil, from: nil, for: nil)
        return found is UITextInput
    }
}

extension UIResponder {
    @objc fileprivate func lecturasCaptureFirstResponder() { TextInputFocus.found = self }
}
