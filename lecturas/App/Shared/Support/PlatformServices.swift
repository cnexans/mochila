import Foundation
import LecturasCore
import UniformTypeIdentifiers

/// Kinds of files the app reads and writes.
enum FileKind {
    case books, lecturas, libreta, pdf, image, folder

    var contentTypes: [UTType] {
        switch self {
        case .books: return [.pdf, Self.epubType, Self.lecturasType, .folder]
        case .lecturas: return [Self.lecturasType]
        case .libreta: return [Self.libretaType]
        case .pdf: return [.pdf]
        case .image: return [.jpeg, .png, .gif, .webP, .heic, .image]
        case .folder: return [.folder]
        }
    }

    var fileExtension: String {
        switch self {
        case .books, .pdf: return "pdf"
        case .lecturas: return "lecturas"
        case .libreta: return "libreta"
        case .image: return "jpg"
        case .folder: return ""
        }
    }

    static let lecturasType = UTType("dev.lecturas.book") ?? UTType(filenameExtension: "lecturas", conformingTo: .zip) ?? .zip
    static let libretaType = UTType("dev.libreta.notebook") ?? UTType(filenameExtension: "libreta", conformingTo: .json) ?? .json
    static let epubType = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub") ?? .data
}

/// Platform pieces the shared views and models call: file panels, the pasteboard, revealing files. macOS implements
/// them with AppKit panels; the iPad app with document pickers.
///
/// UI tests never drive system panels: with `LECTURAS_UI_TEST_OPEN=<path>[:<path>…]` the next «open» returns those
/// files, and with `LECTURAS_UI_TEST_SAVE_DIR=<dir>` saves go to `<dir>/<suggested name>` (docs/APP_NOTES.md).
@MainActor
protocol PlatformServices: AnyObject {
    /// Files and folders to load (PDF, EPUB, .lecturas; several).
    func chooseBooks() async -> [URL]
    func chooseImage() async -> URL?
    func chooseFolder(prompt: String) async -> URL?
    /// Saves a file that `write` writes at the chosen place; returns where (nil when cancelled).
    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL?
    func copyText(_ text: String)
    func reveal(_ url: URL)
    /// Takes the keyboard away from whatever text field has it (Mac: the window's field editor), e.g. the library's
    /// search field when a book opens from a hit.
    func resignTextFocus()
}

extension PlatformServices {
    func resignTextFocus() {}
}

enum UITestFiles {
    static var openPaths: [URL] {
        guard let v = ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_OPEN"], !v.isEmpty else { return [] }
        return v.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    }

    static var saveDirectory: URL? {
        guard let v = ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_SAVE_DIR"], !v.isEmpty else { return nil }
        return URL(fileURLWithPath: v, isDirectory: true)
    }

    /// `<save dir>/<suggestedName>` written by `write` (nil without a save directory).
    static func saveFile(suggestedName: String, write: (URL) throws -> Void) throws -> URL? {
        guard let dir = saveDirectory else { return nil }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(suggestedName)
        try write(url)
        return url
    }
}

/// The defaults the app remembers its per-device settings in (docs/SPEC.md «Per-device settings»): the standard
/// domain, except for XCUITest launches (`LECTURAS_UI_TESTING=1`), which use a separate domain so a test run never
/// changes the user's own settings (`LECTURAS_UI_TEST_FRESH=1` clears it first, for a test's first launch).
enum AppDefaults {
    static let uiTestSuite = "dev.lecturas.Lecturas.uitests"
    static let store: UserDefaults = {
        let env = ProcessInfo.processInfo.environment
        guard env["LECTURAS_UI_TESTING"] == "1", let suite = UserDefaults(suiteName: uiTestSuite) else { return .standard }
        if env["LECTURAS_UI_TEST_FRESH"] == "1" {
            suite.removePersistentDomain(forName: uiTestSuite)
            // Seed the writable test domain. Launch arguments override subsequent edits.
            if let subjects = suite.dictionary(forKey: "LecturasTestSubjects") {
                suite.set(subjects, forKey: "library.localSubjects")
            }
        }
        return suite
    }()
}

/// Where the app's library is (docs/SPEC.md «Library location», D44, D42).
enum AppEnvironment {
    /// The library: `LECTURAS_HOME` in Debug and test builds (and the unsandboxed perf build), else
    /// `~/Library/Application Support/Lecturas` (the container's when sandboxed).
    static var location: LecturasLocation {
        #if DEBUG || PERF_UI
        return LecturasLocation.resolve()
        #else
        var env = ProcessInfo.processInfo.environment
        env["LECTURAS_HOME"] = nil
        return LecturasLocation.resolve(environment: env)
        #endif
    }

    /// D42 test mode: under XCTest, launched with `-LecturasTestMode YES`, or with a library in the temporary
    /// directory. In test mode the Libreta launcher never resolves Libreta by bundle id.
    static var isTestMode: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil { return true }
        if UserDefaults.standard.bool(forKey: "LecturasTestMode") { return true }
        if let home = env["LECTURAS_HOME"], !home.isEmpty {
            let path = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
            if path.hasPrefix(tmp) || path.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/") || path.hasPrefix("/private/var/folders/") {
                return true
            }
        }
        return false
    }

    /// Reduce Motion forced by UI tests (`-LecturasReduceMotion YES`).
    static var forcedReduceMotion: Bool { UserDefaults.standard.bool(forKey: "LecturasReduceMotion") }

    /// A stable id of this launch (indexing claims, D9).
    static let launchId = UUID().uuidString.prefix(8).lowercased()

    /// Debug-only reader state for UI tests and layout reviews, applied to the first reader the launch opens (with
    /// `LECTURAS_UI_TEST_BOOK`): `LECTURAS_UI_TEST_TOOL` (hand | highlight | marker | sticky), `LECTURAS_UI_TEST_NOTES`
    /// (panel | calco), `LECTURAS_UI_TEST_ZOOM` (a PDF zoom factor, 1–8: the iPad's pinch cannot be synthesized at a
    /// precise scale).
    @MainActor static func applyReaderHooks(_ reader: ReaderModel) {
        #if DEBUG
        guard !readerHooksApplied else { return }
        readerHooksApplied = true
        let env = ProcessInfo.processInfo.environment
        if let t = env["LECTURAS_UI_TEST_TOOL"].flatMap(ReaderTool.init(rawValue:)) { reader.tool = t }
        if let z = env["LECTURAS_UI_TEST_ZOOM"].flatMap(Double.init), z > 1 { reader.zoom = min(8, CGFloat(z)) }
        if let m = env["LECTURAS_UI_TEST_NOTES"], !m.isEmpty {
            reader.notes.mode = m == "calco" ? .calco : .panel
            reader.notes.show()
            if m == "calco" { reader.notes.readerPageChanged() }
        }
        #endif
    }

    @MainActor private static var readerHooksApplied = false
}

