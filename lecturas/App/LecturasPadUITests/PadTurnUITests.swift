import LecturasCore
@_spi(Lecturas) import LibretaCore
import XCTest

/// The interactive page turn on iPad (review round 2, docs/APP_NOTES.md «Turning pages»): the page follows the finger
/// and settles back when the drag is short and slow; edge taps turn; the «Curvar» style turns with the finger too.
@MainActor
final class PadTurnUITests: PadUITestCase {
    override var orientation: UIDeviceOrientation { .portrait }

    func test_shortSlowDragSettlesBack_longDragTurns() throws {
        let b = try shared.addPDF("Pasar con el dedo", pages: 6, index: false)
        launch(book: "\(b.id)@2")
        XCTAssertTrue(page(2).waitForExistence(timeout: 15))
        let rest = page(2).frame
        // ~20 pt on screen, slowly: under the commit distance (40 pt), no fling → back to the same page.
        drag(page: 2, from: (300, 420), to: (285, 420), velocity: 40)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertTrue(waitUntil(timeout: 3) { self.page(2).exists && abs(self.page(2).frame.minX - rest.minX) < 1 },
                      "the page did not settle back: \(page(2).frame) vs \(rest)")
        XCTAssertFalse(page(3).exists, "a short slow drag turned the page")
        // A long drag turns.
        drag(page: 2, from: (480, 420), to: (60, 430))
        XCTAssertTrue(page(3).waitForExistence(timeout: uiTimeout), "a long drag did not turn")
        XCTAssertTrue(waitUntil { !self.page(2).exists }, "the previous page stayed in the reader at rest")
        // Backwards past the first page: nothing to turn to (rubber band, then back).
        relaunch(book: "\(b.id)@1")
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        let first = page(1).frame
        drag(page: 1, from: (80, 420), to: (520, 430))
        XCTAssertTrue(waitUntil(timeout: 3) { abs(self.page(1).frame.minX - first.minX) < 1 }, "the first page did not spring back")
    }

    func test_edgeTapsTurn() throws {
        let b = try shared.addPDF("Tocar los bordes", pages: 6, index: false)
        launch(book: "\(b.id)@3")
        XCTAssertTrue(page(3).waitForExistence(timeout: 15))
        // The outer fifth of the page turns (the centre toggles the bars).
        pagePoint(3, 570, 420).tap()
        XCTAssertTrue(page(4).waitForExistence(timeout: uiTimeout), "the right edge did not turn forward")
        XCTAssertTrue(waitUntil { !self.page(3).exists })
        pagePoint(4, 25, 420).tap()
        XCTAssertTrue(page(3).waitForExistence(timeout: uiTimeout), "the left edge did not turn back")
    }

    func test_curlStyleTurnsWithTheFinger() throws {
        let b = try shared.addPDF("Curvar la hoja", pages: 6, index: false)
        launch(book: "\(b.id)@2", arguments: ["-reader.turnStyle", "curl"])
        XCTAssertTrue(page(2).waitForExistence(timeout: 15))
        drag(page: 2, from: (520, 600), to: (40, 560), velocity: 900)
        XCTAssertTrue(page(3).waitForExistence(timeout: uiTimeout), "the curl did not turn forward")
        XCTAssertTrue(waitUntil { !self.page(2).exists }, "the curled page stayed")
        saveScreenshot("turn-curl")
        drag(page: 3, from: (60, 600), to: (560, 560), velocity: 900)
        XCTAssertTrue(page(2).waitForExistence(timeout: uiTimeout), "the curl did not turn back")
    }

    /// Review round 3: back-to-back flings, each starting while the previous turn still settles, all turn (6 flings
    /// 0.5 s apart turned 4 pages: the second touch landed on the incoming page, which took no input).
    func test_rapidFlingsAllTurn() throws {
        let b = try shared.addPDF("Pasar rápido", pages: 14, index: false)
        let log = shared.root.appendingPathComponent("turns-flings.log")
        launch(book: "\(b.id)@2", environment: ["LECTURAS_UI_TEST_TURN_LOG": log.path])
        XCTAssertTrue(page(2).waitForExistence(timeout: 15))
        let win = app.windows.firstMatch
        for _ in 0..<6 {
            win.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.45))
                .press(forDuration: 0.02, thenDragTo: win.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.46)),
                       withVelocity: 2400, thenHoldForDuration: 0)
        }
        XCTAssertTrue(page(8).waitForExistence(timeout: uiTimeout), "6 flings did not reach p. 8: \(visiblePages(upTo: 14))")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let turns = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").filter { $0 == "turn 1" }.count ?? 0
        XCTAssertEqual(turns, 6, "turns logged: \((try? String(contentsOf: log, encoding: .utf8)) ?? "")")
        XCTAssertEqual(visiblePages(upTo: 14), [8])
    }

    /// Review round 3: across an EPUB chapter boundary the next chapter's first page slides in with the finger (a
    /// snapshot rendered ahead) instead of the page rubber-banding and the chapter loading in place; backwards the
    /// previous chapter's last page does.
    func test_epubChapterBoundarySlidesTheNeighbourIn() throws {
        let chapters = (1...5).map { "Texto breve del capítulo \($0): una sola página de lectura para cruzar el borde." }
        let url = shared.files.appendingPathComponent("capitulos-cortos.epub")
        try Fixtures.epub(at: url, title: "Capítulos cortos", author: "Prueba", chapters: chapters)
        let book = try XCTUnwrap(try shared.add([url], index: false).first)
        let log = shared.root.appendingPathComponent("turns-epub.log")
        launch(book: book.id, environment: ["LECTURAS_UI_TEST_TURN_LOG": log.path])
        let web = element(AXID.readerEPUB)
        XCTAssertTrue(web.waitForExistence(timeout: 30), "the EPUB did not open")
        let location = element(AXID.readerLocation)
        // Give the neighbour renderer a moment, then a slow drag with a hold: the page follows the finger.
        func slowDrag(_ from: CGFloat, _ to: CGFloat) {
            let w = app.windows.firstMatch
            w.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5)),
                       withVelocity: 400, thenHoldForDuration: 0.4)
        }
        for k in 1...2 {
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            let before = axText(location)
            slowDrag(0.8, 0.2)
            XCTAssertTrue(waitUntil { self.axText(location) != before }, "the drag across chapter \(k) did not turn: \(before)")
            if k == 1 { saveScreenshot("turn-epub-chapter") }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        let before = axText(location)
        slowDrag(0.2, 0.8)
        XCTAssertTrue(waitUntil { self.axText(location) != before }, "the drag back across a chapter did not turn: \(before)")
        let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        let drags = lines.filter { $0.hasPrefix("drag") }
        XCTAssertEqual(drags, ["drag 1 neighbour=1", "drag 1 neighbour=1", "drag -1 neighbour=1"],
                       "a chapter's neighbour was not on screen beside the page mid-drag: \(lines)")
        XCTAssertEqual(lines.filter { $0.hasPrefix("turn") }, ["turn 1", "turn 1", "turn -1"], "\(lines)")
    }

    /// «PDF crisp at zoom» on iPad (review round 3): at 200 % the page is redrawn at the new scale, so its text keeps
    /// sharp edges. Measured on screenshots: the share of grey (anti-aliasing) pixels per dark pixel in the middle of
    /// the page does not grow much over 100 % (an upscaled 100 % bitmap would roughly double it).
    func test_pdfIsCrispAt200Percent() throws {
        let b = try shared.addPDF("Nitidez al ampliar", pages: 3, index: false)
        launch(book: "\(b.id)@1")
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let flat = try XCTUnwrap(inkProfile(in: page(1).frame))
        relaunch(book: "\(b.id)@1", environment: ["LECTURAS_UI_TEST_ZOOM": "2"])
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        saveScreenshot("zoom-200")
        let zoomed = try XCTUnwrap(inkProfile(in: app.windows.firstMatch.frame.insetBy(dx: 80, dy: 200)))
        XCTContext.runActivity(named: "grey per dark pixel: 100 % \(flat.ratio) (\(flat.dark) dark), 200 % \(zoomed.ratio) (\(zoomed.dark) dark)") { _ in }
        XCTAssertGreaterThan(zoomed.dark, 500, "no text on the zoomed screen")
        XCTAssertLessThan(zoomed.ratio, flat.ratio * 1.5 + 0.2, "the zoomed page is blurry: \(zoomed.ratio) vs \(flat.ratio)")
    }

    /// Dark (< 35 % luminance) and grey (35–85 %) pixels in `rect` (points) of a screenshot.
    private func inkProfile(in rect: CGRect) -> (dark: Int, ratio: Double)? {
        let image = XCUIScreen.main.screenshot().image
        guard let cg = image.cgImage else { return nil }
        let scale = image.scale
        let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)).integral
        guard r.width > 10, r.height > 10, let crop = cg.cropping(to: r) else { return nil }
        let w = crop.width, h = crop.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        var dark = 0, grey = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let l = (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255
            if l < 0.35 { dark += 1 } else if l < 0.85 { grey += 1 }
        }
        return (dark, Double(grey) / Double(max(dark, 1)))
    }
}
