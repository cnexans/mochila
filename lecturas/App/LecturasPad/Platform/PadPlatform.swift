import LecturasCore
import LibretaCore
import UIKit
import UniformTypeIdentifiers

/// Files on iPad (docs/APP_NOTES.md «iPad»): document pickers to load books and choose folders, the share sheet to
/// export (it offers «Guardar en Archivos» and every app that takes the file), «Guardar en Archivos» for the
/// `.libreta` package of the missing-Libreta dialog. UI tests use `LECTURAS_UI_TEST_OPEN` / `LECTURAS_UI_TEST_SAVE_DIR`
/// like the Mac.
@MainActor
final class PadPlatform: NSObject, PlatformServices, UIDocumentPickerDelegate {
    private var continuation: CheckedContinuation<[URL], Never>?
    /// Folders chosen in the picker stay accessible for the rest of the launch (security-scoped).
    private var scoped: [URL] = []

    func chooseBooks() async -> [URL] {
        let test = UITestFiles.openPaths
        if !test.isEmpty { return test }
        // Copies: the picker hands the app its own copy of each file (the original stays where it is).
        return await pick([.pdf, FileKind.epubType, FileKind.lecturasType], multiple: true, asCopy: true)
    }

    func chooseImage() async -> URL? {
        if let first = UITestFiles.openPaths.first { return first }
        return await pick(FileKind.image.contentTypes, multiple: false, asCopy: true).first
    }

    func chooseFolder(prompt: String) async -> URL? {
        if let dir = UITestFiles.saveDirectory { return dir }
        guard let url = await pick([.folder], multiple: false, asCopy: false).first else { return nil }
        if url.startAccessingSecurityScopedResource() { scoped.append(url) }
        return url
    }

    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL? {
        if UITestFiles.saveDirectory != nil { return try UITestFiles.saveFile(suggestedName: suggestedName, write: write) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let url = tmp.appendingPathComponent(suggestedName)
        try write(url)
        if kind == .libreta {
            // «Guardar paquete .libreta…»: «Guardar en Archivos».
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            return await present(picker).first
        }
        return await share(url) ? url : nil
    }

    func copyText(_ text: String) { UIPasteboard.general.string = text }

    func reveal(_ url: URL) {}

    // MARK: Share sheet

    /// The share sheet with one file; true when the user completed an action (saved, sent, copied).
    func share(_ url: URL) async -> Bool {
        guard let top = Self.topController() else { return false }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.maxX - 80, y: 60, width: 1, height: 1)
            pop.permittedArrowDirections = [.up]
        }
        return await withCheckedContinuation { c in
            sheet.completionWithItemsHandler = { _, completed, _, _ in c.resume(returning: completed) }
            top.present(sheet, animated: true)
        }
    }

    // MARK: Pickers

    private func pick(_ types: [UTType], multiple: Bool, asCopy: Bool) async -> [URL] {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = multiple
        return await present(picker)
    }

    private func present(_ picker: UIDocumentPickerViewController) async -> [URL] {
        guard let top = Self.topController() else { return [] }
        picker.delegate = self
        return await withCheckedContinuation { c in
            continuation?.resume(returning: [])
            continuation = c
            top.present(picker, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        continuation?.resume(returning: urls)
        continuation = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        continuation?.resume(returning: [])
        continuation = nil
    }

    /// The view controller on top of the key window (sheets and popovers included).
    static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let root = (scenes.compactMap(\.keyWindow).first ?? scenes.flatMap(\.windows).first)?.rootViewController else { return nil }
        var top = root
        while let p = top.presentedViewController, !p.isBeingDismissed { top = p }
        return top
    }
}

/// Hands files to Libreta on iPad (docs/SPEC.md «Libreta integration»): `UIDocumentInteractionController`'s open-in
/// menu with the file's type (`dev.libreta.notebook` for notes and pages, `com.adobe.pdf` for «Abrir en Libreta»);
/// only apps that open the type are listed and the user picks Libreta. The send counts (channel `share`) when
/// `didEndSendingToApplication` names Libreta's bundle id; another app (the type also conforms to public.json /
/// public.data, so others may be listed) → `SentToOtherApp` and nothing is recorded; no app to offer → false (the
/// missing-Libreta dialog); the menu dismissed without a choice → `CancellationError` (nothing is recorded).
///
/// Test mode (D42): nothing is presented; `LECTURAS_TEST_NO_LIBRETA=1` reports Libreta missing, otherwise the hand-off
/// is recorded in `LECTURAS_TEST_HANDOFF_LOG` (when set) and reported done.
@MainActor
final class PadLibretaLauncher: NSObject, LibretaLauncher, UIDocumentInteractionControllerDelegate {
    private var controller: UIDocumentInteractionController?
    private var continuation: CheckedContinuation<Bool, Error>?
    private var sending = false
    private(set) var lastApplication: String?

    var isAvailable: Bool { true }
    var channel: LibretaPackage.Channel { .share }

    /// The UTI the open-in menu is filtered by.
    static func uti(for url: URL) -> String {
        url.pathExtension.lowercased() == "pdf" ? UTType.pdf.identifier : "dev.libreta.notebook"
    }

    func open(_ url: URL, activate: Bool) async throws -> Bool {
        if AppEnvironment.isTestMode {
            let env = ProcessInfo.processInfo.environment
            if env["LECTURAS_TEST_NO_LIBRETA"] != nil { return false }
            if let log = env["LECTURAS_TEST_HANDOFF_LOG"], !log.isEmpty {
                let line = "\(Self.uti(for: url))\t\(url.lastPathComponent)\n"
                if let h = FileHandle(forWritingAtPath: log) {
                    h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
                } else {
                    try? line.write(toFile: log, atomically: true, encoding: .utf8)
                }
            }
            return true
        }
        guard let top = PadPlatform.topController(), let view = top.view else { return false }
        let c = UIDocumentInteractionController(url: url)
        c.uti = Self.uti(for: url)
        c.name = url.lastPathComponent
        c.delegate = self
        controller = c
        sending = false
        continuation?.resume(throwing: CancellationError())
        continuation = nil
        let rect = CGRect(x: view.bounds.maxX - 150, y: 56, width: 1, height: 1)
        guard c.presentOpenInMenu(from: rect, in: view, animated: true) else {
            controller = nil
            return false
        }
        return try await withCheckedThrowingContinuation { cont in continuation = cont }
    }

    func activate() {}

    func documentInteractionController(_ controller: UIDocumentInteractionController, willBeginSendingToApplication application: String?) {
        sending = true
        lastApplication = application
    }

    /// Libreta's apps (iPad, and the Mac app on Apple silicon): only a hand-off to one of them counts as a send.
    static let libretaBundleIds: Set<String> = ["dev.libreta.LibretaPad", "dev.libreta.Libreta"]

    static func isLibreta(_ application: String?) -> Bool {
        application.map { libretaBundleIds.contains($0) } ?? false
    }

    func documentInteractionController(_ controller: UIDocumentInteractionController, didEndSendingToApplication application: String?) {
        let app = application ?? lastApplication
        if Self.isLibreta(app) { finish(.success(true)) } else { finish(.failure(SentToOtherApp(application: app))) }
    }

    func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
        // When an app was chosen, «will begin sending» comes around the dismissal: wait for it a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.sending else { return }
            self.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ r: Result<Bool, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        controller = nil
        c.resume(with: r)
    }
}
