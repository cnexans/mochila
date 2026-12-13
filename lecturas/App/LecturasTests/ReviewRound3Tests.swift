import CoreGraphics
import LecturasCore
import SwiftUI
import WebKit
import XCTest
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Review round 3 (the iPad Air findings, second pass): the turner with back-to-back turns and the Mac trackpad path,
/// the EPUB neighbour renderer behind cross-chapter turns, and the small wording fixes. Runs on macOS (LecturasTests)
/// and iPadOS (LecturasPadTests).
@MainActor
final class ReviewRound3Tests: XCTestCase {
    private func turner(pages: Int, start: Int) -> (PageTurner, () -> Int) {
        let t = PageTurner()
        var page = start
        t.width = 800
        t.canNext = { page < pages }
        t.canPrevious = { page > 1 }
        t.perform = { page += $0 }
        return (t, { page })
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Turner

    /// A new drag while the previous turn settles lands that turn at once and turns again (6 flings = 6 pages).
    func test_flingsDuringTheSettle_allTurn() {
        let (t, page) = turner(pages: 20, start: 2)
        for _ in 0..<6 {
            for x in stride(from: -10.0, through: -120.0, by: -22.0) { t.dragChanged(translation: x) }
            t.dragEnded(translation: -120, velocity: -1800)
            spin(0.05)
            XCTAssertTrue(t.isSettling || page() > 2)
        }
        waitUntil("the last turn settles") { !t.isSettling }
        XCTAssertEqual(page(), 8)
        XCTAssertEqual(t.offset, 0)
    }

    /// The Mac's two-finger trackpad swipe: scroll deltas move the page; the lift turns with the gesture's velocity.
    func test_trackpadScrollTurnsThePage() {
        let (t, page) = turner(pages: 5, start: 1)
        for _ in 0..<8 {
            t.scrollChanged(-14)
            XCTAssertLessThan(t.offset, 0, "the page does not follow the fingers")
            spin(0.008)
        }
        XCTAssertEqual(t.offset, -112, accuracy: 0.5)
        t.scrollEnded()
        waitUntil("the trackpad turn settles") { !t.isSettling }
        XCTAssertEqual(page(), 2)
        // A small slow scroll settles back.
        t.scrollChanged(10)
        spin(0.3)
        t.scrollEnded()
        waitUntil("the page settles back") { !t.isSettling }
        XCTAssertEqual(page(), 2)
        XCTAssertEqual(t.offset, 0)
    }

    /// An edge tap while a turn settles queues another turn instead of being lost.
    func test_edgeTapDuringTheSettle_turnsAgain() {
        let (t, page) = turner(pages: 10, start: 1)
        t.animateTurn(1)
        spin(0.05)
        XCTAssertTrue(t.isSettling)
        t.animateTurn(1)
        waitUntil("settled") { !t.isSettling }
        XCTAssertEqual(page(), 3)
    }

    // MARK: EPUB neighbours

    #if os(iOS)
    /// iPadOS only (a WKWebView needs an NSApplication the Mac's unhosted xctest does not have).
    /// The renderer lays the next chapter out at the page's size in its hidden web view and keeps a snapshot of its
    /// first page (and the previous chapter's last page) for the cross-chapter slide.
    func test_epubNeighbourRendererSnapshotsTheAdjacentChapters() throws {
        let t = try TestApp()
        let chapters = (1...4).map { "Capítulo de prueba \($0) con texto suficiente para llenar algunas líneas de la página." }
        let book = try t.addEPUB("vecinos.epub", title: "Vecinos", author: "Prueba", chapters: chapters)
        let model = try EPUBReaderModel(library: t.library, book: book)
        let renderer = EPUBNeighbourRenderer()
        let web = renderer.attach(model: model)
        let size = CGSize(width: 420, height: 560)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 500, height: 640))
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        renderer.prepare(spine: 1, size: size, columns: 1)
        waitUntil("both neighbours rendered", timeout: 30) {
            renderer.image(from: 1, dir: 1) != nil && renderer.image(from: 1, dir: -1) != nil
        }
        let next = try XCTUnwrap(renderer.image(from: 1, dir: 1))
        XCTAssertEqual(next.size.width, size.width, accuracy: 1)
        XCTAssertEqual(next.size.height, size.height, accuracy: 1)
        XCTAssertNil(renderer.image(from: 1, dir: 2), "only the adjacent chapters")
        // A new layout (text size) drops the old snapshots and renders again.
        model.settings.sizeIndex += 1
        renderer.prepare(spine: 2, size: size, columns: 1)
        XCTAssertNil(renderer.image(from: 2, dir: -1), "a snapshot of the old layout was kept")
        waitUntil("re-rendered", timeout: 30) { renderer.image(from: 2, dir: 1) != nil }
        renderer.stop()
        withExtendedLifetime(window) {}
    }
    #endif

    // MARK: Wording

    func test_sendCaptionWithoutSheets() {
        let core = "Van al cuaderno «Notas — Libro» en Libreta · Todo enviado"
        XCTAssertEqual(NotesModel.caption(core, sheets: 0), "Van al cuaderno «Notas — Libro» en Libreta · Sin hojas todavía")
        XCTAssertEqual(NotesModel.caption(core, sheets: 2), core)
    }

    func test_scrubberStartLabel() {
        XCTAssertEqual(Scrubber.startLabel("p. 1"), "p. 1")
        XCTAssertEqual(Scrubber.startLabel("p. i"), "p. i")
        XCTAssertEqual(Scrubber.startLabel("p. A"), "p. 1", "a letter label reads like a bug")
        XCTAssertEqual(Scrubber.startLabel("p. Cubierta"), "p. 1")
    }

    func test_epubFichaDoesNotRepeatTheChapterCount() throws {
        let t = try TestApp()
        let book = try t.addEPUB("indice.epub", title: "Índice igual", author: "Prueba", chapters: ["Uno.", "Dos.", "Tres."])
        let facts = FichaModel(library: t.library, book: book).facts(indexing: nil)
        let counts = facts.filter { $0.contains("Capítulos") || $0.contains("Índice:") }
        if book.tocCount == book.chapterCount {
            XCTAssertEqual(counts.count, 1, "\(facts)")
        }
    }
}
