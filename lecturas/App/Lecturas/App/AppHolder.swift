import AppKit
import Combine
import LecturasCore
import LibretaCore
import SwiftUI

/// Opens the library once and keeps the app model (the menu commands and the delegate reach it here).
@MainActor
final class AppHolder: ObservableObject {
    static let shared = AppHolder()
    @Published private(set) var app: AppModel?
    @Published private(set) var loadError: String?
    @Published var focusSearchRequest = 0
    private var pendingOpen: [URL] = []
    private var keys: MacKeyRouter?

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
            let location = AppEnvironment.location
            let library = try Library(location: location)
            let model = try AppModel(library: library, services: MacPlatform(), launcher: MacLibretaLauncher())
            app = model
            observeForCommands(model)
        } catch {
            loadError = UserFacing.message(error)
        }
    }

    private var commandObservers: Set<AnyCancellable> = []

    /// The menu commands observe the holder only: forward the changes that enable or disable them (a reader opened
    /// or closed, the calco shown or hidden), so the Lector menu and its shortcuts work as soon as a book opens.
    private func observeForCommands(_ model: AppModel) {
        model.$reader
            .map { reader -> AnyPublisher<Bool, Never> in
                guard let notes = reader?.notes else { return Just(false).eraseToAnyPublisher() }
                return notes.$visible.combineLatest(notes.$mode).map { $0 && $1 == .calco }.eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &commandObservers)
        model.$reader
            .map { $0.map(ObjectIdentifier.init) }
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } }
            .store(in: &commandObservers)
    }

    func didAppear() {
        guard let app else { return }
        app.libraryModel.startWatching()
        if keys == nil { keys = MacKeyRouter(holder: self) }
        if !pendingOpen.isEmpty {
            open(pendingOpen)
            pendingOpen = []
        }
        // perf-ui: `LECTURAS_PERF_SWEEP=<n>` walks Focus n books forward and back, one animated step every 150 ms, so the
        // frame times are measured without the test runner querying the app while it moves.
        if PerfLog.isEnabled, let n = ProcessInfo.processInfo.environment["LECTURAS_PERF_SWEEP"].flatMap(Int.init), n > 0 {
            let model = app.libraryModel
            for k in 0..<(2 * n) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(k) * 0.15) {
                    FocusCarousel.step(model, by: k < n ? 1 : -1)
                }
            }
        }
        // UI tests and perf runs can start inside a book (`LECTURAS_UI_TEST_BOOK=<id>[@<page>]`).
        if let v = ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_BOOK"], !v.isEmpty {
            let parts = v.split(separator: "@")
            let page = parts.count > 1 ? Int(parts[1]) : nil
            app.openReader(String(parts[0]), at: page.map { .pdf(page: $0, y: nil) })
        }
    }

    /// Files opened from Finder or dropped on the Dock icon: books are loaded, `.lecturas` imported.
    func open(_ urls: [URL]) {
        guard let app else { pendingOpen += urls; return }
        if !app.libraryShown { app.closeReader() }
        app.libraryModel.load(urls)
    }

    func requestSearch() {
        guard let app else { return }
        if let r = app.reader {
            r.showSearch = true
        } else {
            focusSearchRequest += 1
        }
    }
}

struct LoadErrorView: View {
    var message: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 40)).foregroundStyle(Theme.danger)
            Text("No se pudo abrir la biblioteca").font(AppFont.ui(20, .semibold))
            Text(message).foregroundStyle(Theme.text2).multilineTextAlignment(.center).frame(maxWidth: 480).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.ground)
    }
}
