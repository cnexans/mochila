import CoreGraphics
import Foundation
import LecturasCore
import LibretaCore

/// Libreta hand-offs (docs/SPEC.md «Libreta integration», D41, D42): build the file with the core in the outbox, open
/// it with Libreta, record the send when the hand-off succeeded; a missing Libreta shows the fallbacks.
@MainActor
enum LibretaActions {
    /// Libreta's PDF limits («Abrir en Libreta»).
    static let maxPages = 2000
    static let maxBytes: Int64 = 500 * 1024 * 1024

    /// «Abrir en Libreta» of the ficha: a copy «<Título>.pdf» from the outbox, Libreta activated.
    static func openInLibreta(app: AppModel, book: Book) async {
        guard book.format == .pdf else { return }
        if book.pageCount > maxPages || book.byteSize > maxBytes {
            app.alert = .init(title: "No se puede abrir en Libreta", message: "Libreta abre PDFs de hasta 2000 páginas y 500 MB")
            return
        }
        let lib = app.libraryModel.worker
        do {
            let url = try await app.libraryModel.onWorker { _ -> URL in
                let dir = uniqueOutboxFolder(lib.location.outboxURL)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent(AppFileName.make((book.title), ext: "pdf"))
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: lib.location.bookURL(fileName: book.fileName), to: dest)
                return dest
            }
            if try await app.launcher.open(url, activate: true) == false {
                app.libretaMissing = .init(bookId: book.id, package: nil, notesPDF: nil, savePackageName: "")
            }
        } catch is CancellationError {
            return
        } catch is SentToOtherApp {
            return // iPad: the PDF went to another app the user chose; nothing to record.
        } catch {
            app.alert = .init(title: "No se pudo abrir en Libreta", message: UserFacing.message(error))
        }
    }

    /// A folder of its own in the outbox for one hand-off (`tmp/outbox/<id>/`): Libreta may read a package only when
    /// it handles the open event (a cold launch queues it), so a quick second send must not replace the first file
    /// (review round 1). The library's one-day sweep of `tmp/outbox/` removes these folders.
    nonisolated static func uniqueOutboxFolder(_ outbox: URL) -> URL {
        let stamp = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        return outbox.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
    }

    /// The banner's count of a notes send: what Libreta will add. `.changed` carries every non-empty sheet (D40) but
    /// Libreta skips the keys it has, so it adds the new or changed ones (`unsent`). With nothing unsent here the
    /// wording stays neutral: Libreta may still add everything (its notebook was sent to the Papelera and is recreated;
    /// review round 2), and its own banner gives the exact count.
    static func sentWhat(scope: LibretaPackage.Scope, items: Int, unsent: Int) -> String {
        switch scope {
        case .changed:
            if unsent == 0 { return "Libreta agrega lo que le falte" }
            return unsent == 1 ? "1 hoja nueva" : "\(Format.number(unsent)) hojas nuevas"
        default:
            return items == 1 ? "1 hoja" : "\(Format.number(items)) hojas"
        }
    }

    /// «Enviar notas a Libreta» (`changed`), one sheet, copies, or the current page. Returns the banner text.
    @discardableResult
    static func send(app: AppModel, book: Book, scope: LibretaPackage.Scope, pageLabel: String? = nil) async -> String? {
        let lib = app.libraryModel.worker
        let channel = app.launcher.channel
        let pkg: ExportedPackage
        let unsent: Int
        do {
            (pkg, unsent) = try await app.libraryModel.onWorker { _ in
                let base = try LibretaPackage.outboxURL(lib, book: book)
                let dir = uniqueOutboxFolder(base.deletingLastPathComponent())
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(base.lastPathComponent)
                let n = (try? NotesNotebook.unsentCount(lib, bookId: book.id)) ?? 0
                return (try LibretaPackage.export(lib, bookId: book.id, scope: scope, to: url, record: false, channel: channel), n)
            }
        } catch let e as LibretaError where e.code == .invalid {
            // D40: «Enviar notas» always sends every non-empty sheet; the only refusal is a book without content.
            app.libraryModel.show(.init(text: UserFacing.message(e), seconds: 6))
            return nil
        } catch {
            app.alert = .init(title: "No se pudo enviar a Libreta", message: UserFacing.message(error))
            return nil
        }
        do {
            if try await app.launcher.open(pkg.url, activate: false) {
                try? await app.libraryModel.onWorker { _ in
                    try LibretaPackage.recordSend(lib, bookId: book.id, package: pkg, scope: scope, channel: channel)
                }
                let what: String
                if pkg.kind == "page" { what = pageLabel.map { "la \($0)" } ?? "la página" } else {
                    what = sentWhat(scope: scope, items: pkg.items, unsent: unsent)
                }
                let text = "Enviado a «\(NotesNotebook.title(book))» · \(what)"
                app.libraryModel.show(.init(text: text, actionTitle: "Abrir en Libreta", action: { app.launcher.activate() }, seconds: 8))
                app.reader?.sendsChanged()
                return text
            } else {
                let isPage = pkg.kind == "page"
                app.libretaMissing = .init(bookId: book.id, package: pkg.url, notesPDF: isPage ? {
                    guard book.format == .pdf, case .page(let n) = scope else { return nil }
                    return try await ExportActions.pagePDF(app: app, book: book, page: n)
                } : {
                    try await ExportActions.notesPDF(app: app, book: book)
                }, savePackageName: pkg.url.lastPathComponent)
                return nil
            }
        } catch is CancellationError {
            // iPad: the open-in menu was dismissed without choosing an app. Nothing was sent.
            return nil
        } catch let other as SentToOtherApp {
            // iPad: the file went to another app; Libreta got nothing, so nothing is recorded.
            let text = "Enviado a otra app\(other.application.map { " (\($0))" } ?? ""): no cuenta como enviado a Libreta"
            app.libraryModel.show(.init(text: text, seconds: 6))
            return text
        } catch {
            app.alert = .init(title: "No se pudo enviar a Libreta", message: UserFacing.message(error))
            return nil
        }
    }

    /// «Guardar paquete .libreta…» of the missing-Libreta dialog (channel `file`).
    static func savePackage(app: AppModel, missing: AppModel.LibretaMissing) async {
        guard let src = missing.package else { return }
        do {
            _ = try await app.services.saveFile(suggestedName: missing.savePackageName, kind: .libreta) { dest in
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: src, to: dest)
            }
        } catch {
            app.alert = .init(title: "No se pudo guardar", message: UserFacing.message(error))
        }
    }
}

/// «Exportar» of the ficha and the reader.
@MainActor
enum ExportActions {
    static func lecturas(app: AppModel, book: Book) async {
        let name = AppFileName.make((book.title), ext: "lecturas")
        do {
            if let url = try await saveOnWorker(app: app, name: name, kind: .lecturas, { lib, url in
                _ = try LecturasArchive.export(lib, bookId: book.id, to: url)
            }) {
                app.libraryModel.show(.init(text: "Exportado: \(url.lastPathComponent)", seconds: 5))
            }
        } catch {
            app.alert = .init(title: "No se pudo exportar", message: UserFacing.message(error))
        }
    }

    static func annotatedPDF(app: AppModel, book: Book) async {
        let stem = (book.fileName as NSString).deletingPathExtension
        let name = AppFileName.make(("\(stem) (anotado)"), ext: "pdf")
        do {
            if let url = try await saveOnWorker(app: app, name: name, kind: .pdf, { lib, url in
                _ = try AnnotatedPDF.write(lib, bookId: book.id, to: url)
            }) {
                app.libraryModel.show(.init(text: "Exportado: \(url.lastPathComponent)", seconds: 5))
            }
        } catch {
            app.alert = .init(title: "No se pudo exportar", message: UserFacing.message(error))
        }
    }

    static func notesPackage(app: AppModel, book: Book) async {
        let name = AppFileName.make((NotesNotebook.title(book)), ext: "libreta")
        do {
            if let url = try await saveOnWorker(app: app, name: name, kind: .libreta, { lib, url in
                let pkg = try LibretaPackage.export(lib, bookId: book.id, scope: .all, to: url, record: false, channel: .file)
                try LibretaPackage.recordSend(lib, bookId: book.id, package: pkg, scope: .all, channel: .file)
            }) {
                app.libraryModel.show(.init(text: "Exportado: \(url.lastPathComponent)", seconds: 5))
            }
        } catch {
            app.alert = .init(title: "No se pudo exportar", message: UserFacing.message(error))
        }
    }

    @discardableResult
    static func notesPDF(app: AppModel, book: Book) async throws -> URL? {
        let name = AppFileName.make((NotesNotebook.title(book)), ext: "pdf")
        let url = try await saveOnWorker(app: app, name: name, kind: .pdf, { lib, url in
            _ = try NotesPDF.write(lib, bookId: book.id, to: url)
        })
        if let url { app.libraryModel.show(.init(text: "Exportado: \(url.lastPathComponent)", seconds: 5)) }
        return url
    }

    /// «Notas como PDF…» with errors shown as an alert.
    static func notesPDFReporting(app: AppModel, book: Book) async {
        do { _ = try await notesPDF(app: app, book: book) } catch {
            app.alert = .init(title: "No se pudo exportar", message: UserFacing.message(error))
        }
    }

    /// One page as PDF (the missing-Libreta fallback of «Enviar página actual»).
    static func pagePDF(app: AppModel, book: Book, page: Int) async throws -> URL? {
        let name = AppFileName.make(("\(book.title) · p. \(page)"), ext: "pdf")
        return try await saveOnWorker(app: app, name: name, kind: .pdf, { lib, url in
            try PDFPageExport.write(lib, book: book, page: page, to: url)
        })
    }

    /// The save panel, then `write` on the worker queue into a temporary file that is moved into place.
    private static func saveOnWorker(app: AppModel, name: String, kind: FileKind,
                                     _ write: @escaping (Library, URL) throws -> Void) async throws -> URL? {
        let lib = app.libraryModel.worker
        let tmp = lib.location.tmpURL.appendingPathComponent("export-\(UUID().uuidString)").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: tmp.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent()) }
        try await app.libraryModel.onWorker { _ in try write(lib, tmp) }
        return try await app.services.saveFile(suggestedName: name, kind: kind) { dest in
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: tmp, to: dest)
        }
    }
}

/// A single PDF page copied as vectors (CoreGraphics PDF context).
enum PDFPageExport {
    static func write(_ library: Library, book: Book, page: Int, to url: URL) throws {
        guard let doc = CGPDFDocument(library.location.bookURL(fileName: book.fileName) as CFURL), let p = doc.page(at: page) else {
            throw LibretaError(.invalid, "No se pudo leer la página \(page)")
        }
        var box = p.getBoxRect(.cropBox)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw LibretaError(.io, "No se pudo escribir el PDF") }
        ctx.beginPDFPage(nil)
        ctx.drawPDFPage(p)
        ctx.endPDFPage()
        ctx.closePDF()
    }
}

/// File names the app suggests for exports and hand-offs: the core's sanitizing (FileNaming.sanitize), cut at a
/// cluster boundary so the name stays under 200 UTF-8 bytes.
enum AppFileName {
    static func make(_ stem: String, ext: String) -> String {
        var s = FileNaming.sanitize(stem)
        if s.isEmpty { s = "Sin título" }
        let budget = 200 - ext.utf8.count - 1
        if s.utf8.count > budget {
            var out = ""
            for c in s where out.utf8.count + String(c).utf8.count <= budget - 3 { out.append(c) }
            s = out.trimmingCharacters(in: .whitespaces) + "…"
        }
        return s + "." + ext
    }
}
