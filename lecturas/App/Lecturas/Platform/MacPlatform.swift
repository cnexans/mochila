import AppKit
import LecturasCore
import LibretaCore
import UniformTypeIdentifiers

/// File panels, the pasteboard and Finder on macOS. UI tests never drive system panels: `LECTURAS_UI_TEST_OPEN` and
/// `LECTURAS_UI_TEST_SAVE_DIR` replace them (docs/APP_NOTES.md «UI tests»).
@MainActor
final class MacPlatform: PlatformServices {
    func chooseBooks() async -> [URL] {
        let test = UITestFiles.openPaths
        if !test.isEmpty { return test }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = FileKind.books.contentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "Cargar"
        panel.message = "Elegí PDFs, EPUBs, paquetes .lecturas o carpetas. Lecturas guarda su propia copia."
        return await run(panel) == .OK ? panel.urls : []
    }

    func chooseImage() async -> URL? {
        if let first = UITestFiles.openPaths.first { return first }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = FileKind.image.contentTypes
        panel.allowsMultipleSelection = false
        panel.prompt = "Usar como portada"
        return await run(panel) == .OK ? panel.url : nil
    }

    func chooseFolder(prompt: String) async -> URL? {
        if let dir = UITestFiles.saveDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return await run(panel) == .OK ? panel.url : nil
    }

    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL? {
        if UITestFiles.saveDirectory != nil { return try UITestFiles.saveFile(suggestedName: suggestedName, write: write) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = Array(kind.contentTypes.prefix(1))
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard await run(panel) == .OK, let url = panel.url else { return nil }
        try write(url)
        return url
    }

    func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func resignTextFocus() {
        for w in NSApp.windows where w.firstResponder is NSText { w.makeFirstResponder(nil) }
    }

    private func run(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow { return await panel.beginSheetModal(for: window) }
        return panel.runModal()
    }
}

/// Hands packages and PDFs to Libreta with Launch Services (docs/SPEC.md «Libreta integration», D41, D42).
///
/// Normal mode: Libreta is found by its bundle id `dev.libreta.Libreta`; notes are opened without activating it
/// (Libreta receives in the background), «Abrir en Libreta» activates it. Test mode (D42: under XCTest, with
/// `-LecturasTestMode YES`, or with a library in the temporary directory) never resolves Libreta by bundle id: with
/// `LECTURAS_LIBRETA_APP` (a Debug Libreta.app) and `LECTURAS_TEST_LIBRETA_HOME` (under the temporary directory) it
/// launches a new instance of that app with that `LIBRETA_HOME`; without them it only reports the hand-off as done.
@MainActor
final class MacLibretaLauncher: LibretaLauncher {
    static let bundleId = "dev.libreta.Libreta"
    private let testMode: Bool
    private let environment: [String: String]
    /// Instances this launcher started in test mode (the UI test terminates them).
    private(set) var launched: [NSRunningApplication] = []
    /// What the last hand-off opened (logic tests).
    private(set) var opened: [(url: URL, activate: Bool)] = []

    init(testMode: Bool = AppEnvironment.isTestMode, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.testMode = testMode
        self.environment = environment
    }

    var libretaURL: URL? {
        if testMode {
            guard let p = environment["LECTURAS_LIBRETA_APP"], !p.isEmpty else { return nil }
            return URL(fileURLWithPath: p)
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleId)
    }

    var isAvailable: Bool { testMode || libretaURL != nil }

    /// The test-mode `LIBRETA_HOME`: only a directory under the temporary directory is accepted (D42).
    var testLibretaHome: String? {
        guard let h = environment["LECTURAS_TEST_LIBRETA_HOME"], !h.isEmpty else { return nil }
        let path = URL(fileURLWithPath: h).resolvingSymlinksInPath().path
        // resolvingSymlinksInPath turns /private/tmp/x into /tmp/x: accept both spellings.
        let tmps = [URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/", "/private/tmp/", "/tmp/",
                    "/private/var/folders/", "/var/folders/"]
        return tmps.contains(where: { path.hasPrefix($0) }) && !path.contains("/../") ? path : nil
    }

    func open(_ url: URL, activate: Bool) async throws -> Bool {
        if testMode {
            opened.append((url, activate))
            guard let app = libretaURL else {
                // No Libreta to launch: «Sin Libreta» unless the tests asked for a missing one.
                return environment["LECTURAS_TEST_NO_LIBRETA"] == nil
            }
            guard let home = testLibretaHome else {
                throw LibretaError(.invalid, "LECTURAS_TEST_LIBRETA_HOME tiene que estar en el directorio temporal")
            }
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = false
            config.environment = ["LIBRETA_HOME": home]
            let running = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
            launched.append(running)
            return true
        }
        guard let app = libretaURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        opened.append((url, activate))
        return true
    }

    func activate() {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleId).first {
            running.activate()
        } else if !testMode, let app = libretaURL {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
