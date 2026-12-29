import Foundation
import LecturasCore
import LibretaCore
import SwiftUI

/// Hands files to Libreta (docs/SPEC.md «Libreta integration», D41, D42). Mac: Launch Services; iPad: open-in.
@MainActor
protocol LibretaLauncher: AnyObject {
    /// Whether a Libreta that can receive is reachable (Mac: installed; test mode: always).
    var isAvailable: Bool { get }
    /// Opens `url` with Libreta. Returns false when Libreta is missing (the app then explains it). `activate` brings
    /// Libreta to the front («Abrir en Libreta»); notes are delivered in the background (D41).
    func open(_ url: URL, activate: Bool) async throws -> Bool
    /// Brings Libreta to the front («Abrir en Libreta» of the sent banner).
    func activate()
    /// How a send is recorded (`sends.channel`): Mac `open-with`, iPad `share`.
    var channel: LibretaPackage.Channel { get }
}

extension LibretaLauncher {
    var channel: LibretaPackage.Channel { .openWith }
}

/// The iPad's open-in menu handed the file to an app that is not Libreta: nothing reached Libreta, so the send is not
/// recorded (the sheets keep their «Sin enviar» / «Cambiada» state).
struct SentToOtherApp: Error {
    var application: String?
}

/// The app's root state: the library, the open reader, the platform services.
@MainActor
final class AppModel: ObservableObject {
    let library: Library
    let libraryModel: LibraryModel
    let services: PlatformServices
    let launcher: LibretaLauncher
    @Published var reader: ReaderModel?
    /// The reader is fading out: it takes no more input, so a quick tap on «Leer» reaches the library (review round 3).
    @Published private(set) var readerClosing = false
    @Published var showSettings = false
    @Published var alert: AppAlert?
    /// Libreta is missing: «Para enviar a Libreta necesitás tener Libreta instalada.» with the fallbacks.
    @Published var libretaMissing: LibretaMissing?

    struct AppAlert: Identifiable {
        let id = UUID()
        var title: String
        var message: String
    }

    struct LibretaMissing: Identifiable {
        let id = UUID()
        var bookId: String
        /// What was being sent: notes package (`sheets`) or a page.
        var package: URL?
        var notesPDF: (() async throws -> URL?)?
        var savePackageName: String
    }

    init(library: Library, services: PlatformServices, launcher: LibretaLauncher) throws {
        self.library = library
        self.services = services
        self.launcher = launcher
        FontRegistry.registerBundledFonts()
        libraryModel = try LibraryModel(library: library)
        // Launch maintenance: purge pending deletions (D16) and reconcile the notes store (D38).
        libraryModel.purgeDeleted()
        let worker = libraryModel.worker
        DispatchQueue.global(qos: .utility).async {
            _ = try? NotesNotebook.reconcile(worker, repair: true)
        }
    }

    /// An EPUB being opened (its container, package, table of contents and progression counts are read off the main
    /// thread): the reader's frame shows at once with a spinner (review round 1: a large EPUB blocked the UI 6–13 s).
    struct OpeningBook: Equatable {
        var bookId: String
        var title: String
        var token: Int
    }
    @Published private(set) var opening: OpeningBook?
    private var openToken = 0
    private let openQueue = DispatchQueue(label: "dev.lecturas.open", qos: .userInitiated)

    /// The library is on screen (no reader, nothing opening).
    var libraryShown: Bool { reader == nil && opening == nil }

    /// Opens the reader on a book (at `locator`, else the stored progress), optionally with an in-book search primed
    /// (a text hit of the library search: CA3). PDFs open at once; EPUBs are prepared in the background first.
    func openReader(_ bookId: String, at locator: Locator? = nil, search: String? = nil) {
        guard let book = libraryModel.book(bookId) else { return }
        libraryModel.ficha = nil
        libraryModel.shelfCard = nil
        services.resignTextFocus()
        guard book.format == .epub else {
            present(book, at: locator, search: search, prepared: nil)
            return
        }
        openToken += 1
        let token = openToken
        withAnimation(.easeInOut(duration: 0.22)) { opening = OpeningBook(bookId: book.id, title: book.title, token: token) }
        let url = library.location.bookURL(fileName: book.fileName)
        openQueue.async { [weak self] in
            let started = Date()
            let box = PreparedEPUB()
            do {
                let e = try EPUBBook(url: url)
                _ = e.outline()
                _ = e.letterCounts()
                box.book = e
            } catch {
                box.error = error
            }
            let ms = Date().timeIntervalSince(started) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.opening?.token == token else { return }
                    PerfLog.record(.epubOpen, ms)
                    if let e = box.book {
                        self.present(book, at: locator, search: search, prepared: e)
                    } else {
                        self.opening = nil
                        self.alert = AppAlert(title: "No se puede abrir «\(book.title)»", message: UserFacing.message(box.error ?? LibretaError(.io, "")))
                    }
                }
            }
        }
    }

    /// «Biblioteca» while an EPUB is still opening.
    func cancelOpening() {
        openToken += 1
        withAnimation(.easeInOut(duration: 0.22)) { opening = nil }
    }

    private func present(_ book: Book, at locator: Locator?, search: String?, prepared: EPUBBook?) {
        do {
            let r = try ReaderModel(app: self, book: book, at: locator, search: search, preparedEPUB: prepared)
            readerClosing = false
            withAnimation(.easeInOut(duration: 0.22)) {
                opening = nil
                reader = r
            }
            AppEnvironment.applyReaderHooks(r)
        } catch {
            opening = nil
            alert = AppAlert(title: "No se puede abrir «\(book.title)»", message: UserFacing.message(error))
        }
    }

    func closeReader() {
        reader?.close()
        cancelOpening()
        readerClosing = true
        withAnimation(.easeInOut(duration: 0.22)) { reader = nil }
        libraryModel.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            if self?.reader == nil { self?.readerClosing = false }
        }
    }

    /// Going to the background: save, flush logs, purge pending deletions.
    func willResignActive() {
        reader?.saveProgressNow()
        PerfLog.flush()
    }

    func willTerminate() {
        reader?.close()
        libraryModel.indexing.shutdown()
        libraryModel.dismissBanner()
        PerfLog.flush()
    }
}

/// An EPUB prepared on the open queue and handed to the main actor once (never used from two threads at a time).
private final class PreparedEPUB: @unchecked Sendable {
    var book: EPUBBook?
    var error: Error?
}
