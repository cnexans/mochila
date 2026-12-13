import CoreGraphics
import LecturasCore
import SwiftUI
import WebKit
import XCTest

/// Review round 2 (the user's iPad Air findings): the interactive page turn's physics and turner, the sticky card's
/// placement inside the page area, the notes sheet's fit, the adaptive breakpoints and the tool hints. Runs on macOS
/// (LecturasTests) and iPadOS (LecturasPadTests).
@MainActor
final class ReviewRound2Tests: XCTestCase {
    func testScrubCoalescesPreviewsAndDropsPendingWorkOnRelease() {
        var queue = ScrubPreviews()
        XCTAssertEqual(queue.request(1), 1)
        for page in 2...543 { XCTAssertNil(queue.request(page)) }
        XCTAssertEqual(queue.completed(), 543)
        XCTAssertNil(queue.request(900))
        XCTAssertNil(queue.request(nil))
        XCTAssertNil(queue.completed())
        XCTAssertEqual(queue.request(13), 13)
        XCTAssertNil(queue.completed())
    }

    func testSlowDragOnMovingPageIsNotATap() {
        let local = PointerDrag(start: .zero, location: CGPoint(x: -2, y: 0),
                                translation: CGSize(width: -2, height: 0), predictedEndTranslation: .zero)
        XCTAssertTrue(local.compensatingPageMotion(0).isTap)
        for direction in [-1, 1] {
            let drag = local.compensatingPageMotion(CGFloat(direction * 95))
            XCTAssertFalse(drag.isTapLike)
            XCTAssertFalse(drag.isTap)
            XCTAssertEqual(drag.location, local.location)
            XCTAssertEqual(PageTurnPhysics.decide(translation: drag.translation.width, velocity: 0,
                                                  canPrevious: true, canNext: true), -direction)
        }
    }

    func testPortraitNotesCanSitBesideBookWithoutClipping() {
        XCTAssertTrue(NotesModel.supportsPortraitSplit(CGSize(width: 820, height: 1040)))
        XCTAssertFalse(NotesModel.supportsPortraitSplit(CGSize(width: 590, height: 1040)))
        let paper = CGSize(width: 612, height: 792)
        let fit = NotesPanel.sheetFit(available: CGSize(width: 420, height: 480), paper: paper, whole: true)
        XCTAssertLessThanOrEqual(fit.size.height + 68, 480)
        XCTAssertEqual(fit.size.width / fit.size.height, 612.0 / 792, accuracy: 0.005)
    }

    // MARK: Turn decision

    func test_turnDecision_distanceFlingAndCancel() {
        typealias P = PageTurnPhysics
        // ≥ 40 pt turns towards the drag; less settles back.
        XCTAssertEqual(P.decide(translation: -41, velocity: 0, canPrevious: true, canNext: true), 1)
        XCTAssertEqual(P.decide(translation: 45, velocity: 0, canPrevious: true, canNext: true), -1)
        XCTAssertEqual(P.decide(translation: -30, velocity: -100, canPrevious: true, canNext: true), 0)
        // A fling turns whatever the distance…
        XCTAssertEqual(P.decide(translation: -12, velocity: -650, canPrevious: true, canNext: true), 1)
        XCTAssertEqual(P.decide(translation: 10, velocity: 900, canPrevious: true, canNext: true), -1)
        // …and flicking back against a long drag cancels it (drag back and release).
        XCTAssertEqual(P.decide(translation: -300, velocity: 800, canPrevious: true, canNext: true), 0)
        XCTAssertEqual(P.decide(translation: 300, velocity: -800, canPrevious: true, canNext: true), 0)
        // Nothing beyond the first and last page.
        XCTAssertEqual(P.decide(translation: -300, velocity: -900, canPrevious: true, canNext: false), 0)
        XCTAssertEqual(P.decide(translation: 300, velocity: 900, canPrevious: false, canNext: true), 0)
        XCTAssertEqual(P.decide(translation: 0, velocity: 0, canPrevious: true, canNext: true), 0)
    }

    func test_turnOffset_followsTheFingerAndRubberBandsAtTheEnds() {
        typealias P = PageTurnPhysics
        // Towards an existing neighbour the page follows exactly (up to one page).
        XCTAssertEqual(P.offset(base: 0, translation: -120, width: 800, canPrevious: true, canNext: true), -120)
        XCTAssertEqual(P.offset(base: 0, translation: 260, width: 800, canPrevious: true, canNext: true), 260)
        XCTAssertEqual(P.offset(base: 0, translation: -2000, width: 800, canPrevious: true, canNext: true), -800)
        // At the last page it resists: less than the finger, more the farther, never a page.
        let a = P.offset(base: 0, translation: -100, width: 800, canPrevious: true, canNext: false)
        let b = P.offset(base: 0, translation: -400, width: 800, canPrevious: true, canNext: false)
        XCTAssertLessThan(a, 0)
        XCTAssertGreaterThan(a, -100)
        XCTAssertLessThan(b, a)
        XCTAssertGreaterThan(b, -400)
        XCTAssertGreaterThan(P.offset(base: 0, translation: -100_000, width: 800, canPrevious: true, canNext: false), -800)
        XCTAssertEqual(P.rubberBand(0, dimension: 800), 0)
        XCTAssertEqual(P.rubberBand(-50, dimension: 800), -P.rubberBand(50, dimension: 800))
    }

    func test_spring_settlesOnTargetAndUsesTheGestureVelocity() {
        let s = PageTurnPhysics.Spring.turn
        func time(from x: CGFloat, v: CGFloat, to target: CGFloat) -> (t: CGFloat, overshoot: CGFloat) {
            var x = x, v = v, t: CGFloat = 0, over: CGFloat = 0
            while !PageTurnPhysics.Spring.settled(x: x, v: v, target: target) && t < 3 {
                (x, v) = s.step(x: x, v: v, target: target, dt: 1.0 / 120)
                over = max(over, target < 0 ? target - x : x - target)
                t += 1.0 / 120
            }
            return (t, over)
        }
        let slow = time(from: -100, v: 0, to: -800)
        let fast = time(from: -100, v: -3000, to: -800)
        XCTAssertLessThan(slow.t, 1.2, "the settle takes \(slow.t) s")
        XCTAssertLessThan(fast.t, slow.t, "a fling does not finish sooner (\(fast.t) vs \(slow.t))")
        // Nearly critically damped: no visible bounce from rest.
        XCTAssertLessThan(slow.overshoot, 8)
        let back = time(from: -30, v: 0, to: 0)
        XCTAssertLessThan(back.t, 1.0)
    }

    func test_velocityTracker_fromTrackpadDeltas() {
        var v = VelocityTracker()
        let t0: TimeInterval = 100
        for i in 0...6 { v.add(CGFloat(-20 * i), at: t0 + Double(i) * 0.01) }
        XCTAssertEqual(v.velocity(at: t0 + 0.06), -2000, accuracy: 1)
        XCTAssertEqual(v.velocity(at: t0 + 1), 0, "old samples are forgotten")
    }

    // MARK: Turner

    func test_turner_dragFollowsTheFingerThenTurnsOnRelease() {
        let t = PageTurner()
        var page = 5
        t.width = 824
        t.canNext = { page < 9 }
        t.canPrevious = { page > 1 }
        t.perform = { page += $0 }
        t.dragChanged(translation: -10)
        XCTAssertEqual(t.offset, -10, "the page does not follow the drag")
        t.dragChanged(translation: -300)
        XCTAssertEqual(t.offset, -300)
        XCTAssertEqual(page, 5, "the page turned before the release")
        t.dragEnded(translation: -300, velocity: -400)
        XCTAssertTrue(waitFor { page == 6 && t.offset == 0 && !t.isSettling }, "the release did not settle on the next page")
    }

    func test_turner_dragBackCancels() {
        let t = PageTurner()
        var page = 5
        t.width = 824
        t.canNext = { true }
        t.canPrevious = { true }
        t.perform = { page += $0 }
        t.dragChanged(translation: -260)
        t.dragChanged(translation: -20)
        t.dragEnded(translation: -20, velocity: 60)
        XCTAssertTrue(waitFor { t.offset == 0 && !t.isSettling })
        XCTAssertEqual(page, 5, "a drag brought back turned the page")
    }

    func test_turner_rapidTurnsFinishThePendingOne() {
        let t = PageTurner()
        var page = 1
        t.width = 600
        t.canNext = { page < 10 }
        t.canPrevious = { page > 1 }
        t.perform = { page += $0 }
        XCTAssertTrue(t.animateTurn(1))
        XCTAssertTrue(t.animateTurn(1), "a second key press while the first turn slides")
        XCTAssertEqual(page, 2, "the first turn did not finish at once")
        XCTAssertTrue(waitFor { page == 3 && !t.isSettling })
        page = 10
        XCTAssertFalse(t.animateTurn(1), "no page after the last")
    }

    func test_turner_withoutNeighbourTurnsInPlace_andReduceMotion() {
        let t = PageTurner()
        var page = 3
        t.width = 600
        t.canNext = { true }
        t.canPrevious = { true }
        t.hasNeighbour = { _ in false } // the next EPUB chapter is not in the web view
        t.perform = { page += $0 }
        t.dragChanged(translation: -200)
        XCTAssertGreaterThan(t.offset, -200, "towards a missing neighbour the page rubber-bands")
        XCTAssertLessThan(t.offset, 0)
        t.dragEnded(translation: -200, velocity: -500)
        XCTAssertEqual(page, 4, "the chapter turn happens at the release")
        XCTAssertTrue(waitFor { t.offset == 0 && !t.isSettling })

        let r = PageTurner()
        var p2 = 3
        r.reduceMotion = true
        r.canNext = { true }
        r.canPrevious = { true }
        r.perform = { p2 += $0 }
        r.dragChanged(translation: -200)
        XCTAssertEqual(r.offset, 0, "Reduce Motion: the page does not move")
        r.dragEnded(translation: -200, velocity: 0)
        XCTAssertEqual(p2, 4)
        XCTAssertTrue(r.animateTurn(-1))
        XCTAssertEqual(p2, 3)
    }

    private func waitFor(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    // MARK: Sticky card

    func test_stickyCard_staysInsideThePageArea() {
        let bounds = CGRect(x: 0, y: 0, width: 820, height: 900)
        let card = CGSize(width: 250, height: 260)
        func inside(_ o: CGPoint) -> Bool {
            bounds.insetBy(dx: StickyCardPlacement.margin - 0.5, dy: StickyCardPlacement.margin - 0.5)
                .contains(CGRect(origin: o, size: card))
        }
        // Left margin (review round 2: x = −81): to the right of the icon.
        let left = StickyCardPlacement.origin(icon: CGRect(x: 4, y: 400, width: 22, height: 22), card: card, in: bounds)
        XCTAssertTrue(inside(left), "\(left)")
        XCTAssertGreaterThan(left.x, 26)
        // Right margin: to the left of the icon.
        let right = StickyCardPlacement.origin(icon: CGRect(x: 790, y: 400, width: 22, height: 22), card: card, in: bounds)
        XCTAssertTrue(inside(right), "\(right)")
        XCTAssertLessThan(right.x + card.width, 790)
        // Low on the page: above the scrubber (the area's bottom).
        let low = StickyCardPlacement.origin(icon: CGRect(x: 400, y: 880, width: 22, height: 22), card: card, in: bounds)
        XCTAssertTrue(inside(low), "\(low)")
        // High: below the bars (the area's top).
        let high = StickyCardPlacement.origin(icon: CGRect(x: 400, y: 0, width: 22, height: 22), card: card, in: bounds)
        XCTAssertTrue(inside(high), "\(high)")
        // A page area shorter than the card (keyboard up): pinned to the top margin, never above it.
        let short = StickyCardPlacement.origin(icon: CGRect(x: 400, y: 100, width: 22, height: 22), card: card,
                                               in: CGRect(x: 0, y: 0, width: 820, height: 200))
        XCTAssertEqual(short.y, StickyCardPlacement.margin)
    }

    // MARK: Notes sheet

    func test_notesSheet_fitsTheWidthAtThePapersRatio() {
        // iPad Air portrait: the panel below the book is 820 wide.
        let a4 = CGSize(width: 595, height: 842)
        let w = NotesPanel.sheetFit(available: CGSize(width: 820, height: 330), paper: a4, whole: false)
        XCTAssertEqual(w.size.width, 820 - 2 * NotesPanel.padding, accuracy: 1)
        XCTAssertEqual(w.size.height / w.size.width, 842 / 595, accuracy: 0.01)
        // «Ver la hoja entera»: the whole sheet in the visible height.
        let whole = NotesPanel.sheetFit(available: CGSize(width: 820, height: 600), paper: a4, whole: true)
        XCTAssertLessThanOrEqual(whole.size.height, 600 - 2 * NotesPanel.padding - NotesPanel.captionHeight)
        XCTAssertEqual(whole.size.height / whole.size.width, 842 / 595, accuracy: 0.01)
        // Landscape side panel (444 pt): the width, whatever the panel's height.
        let side = NotesPanel.sheetFit(available: CGSize(width: 444, height: 700), paper: CGSize(width: 612, height: 792), whole: false)
        XCTAssertEqual(side.size.width, 444 - 2 * NotesPanel.padding, accuracy: 1)
        XCTAssertEqual(side.scale, (444 - 2 * NotesPanel.padding) / 612, accuracy: 0.001)
    }

    // MARK: Wording

    func test_toolHints_shortFormsAndPlatformWording() {
        for t in ReaderTool.allCases {
            XCTAssertLessThan(t.shortHint.count, t.hint.count, "\(t)")
            XCTAssertLessThanOrEqual(t.shortHint.count, 26, "\(t): «\(t.shortHint)»")
        }
        #if os(iOS)
        XCTAssertFalse(ReaderTool.sticky.hint.contains("clic"), "mouse wording on iPad: «\(ReaderTool.sticky.hint)»")
        XCTAssertTrue(ReaderTool.sticky.hint.hasPrefix("Tocá"))
        #else
        XCTAssertTrue(ReaderTool.sticky.hint.hasPrefix("Hacé clic"))
        #endif
    }

    func test_turnChoices_byPlatform() {
        #if os(iOS)
        XCTAssertEqual(PageTurnChoice.allCases, [.slide, .curl, .scroll])
        XCTAssertEqual(PageTurnChoice(continuous: false, style: "curl"), .curl)
        #else
        XCTAssertEqual(PageTurnChoice.allCases, [.slide, .scroll])
        XCTAssertEqual(PageTurnChoice(continuous: false, style: "curl"), .slide, "no curl on the Mac")
        #endif
        XCTAssertEqual(PageTurnChoice(continuous: true, style: "slide"), .scroll)
        XCTAssertEqual(PageTurnChoice.slide.title, "Deslizar")
    }

    /// A tap outside the card (or another note) closes it with what was typed: the draft is saved, not lost with the
    /// empty note (iPad, review round 2).
    func test_stickyDraft_isSavedWhenTheCardClosesFromOutside() throws {
        let t = try TestApp()
        let b = try t.addPDF("s.pdf", title: "Notas", author: "A", pages: 2)
        let r = try t.open(b)
        let first = try XCTUnwrap(r.addSticky(page: 1, at: CGPoint(x: 100, y: 100)))
        r.stickyTyping = true
        r.stickyDraft = (first.id, "Escrita sin Listo")
        r.closeSticky()
        XCTAssertEqual(r.stickies.first { $0.id == first.id }?.text, "Escrita sin Listo", "the draft was lost (or the note deleted)")
        XCTAssertFalse(r.stickyTyping)
        // Opening another note saves the draft of the one that was open.
        let second = try XCTUnwrap(r.addSticky(page: 2, at: CGPoint(x: 120, y: 300)))
        r.stickyDraft = (second.id, "Segunda")
        r.openSticky = first.id
        XCTAssertEqual(r.stickies.first { $0.id == second.id }?.text, "Segunda")
        XCTAssertNil(r.stickyDraft)
        t.app.closeReader()
    }

    func test_banner_neutralWhenNothingIsUnsent() {
        XCTAssertEqual(LibretaActions.sentWhat(scope: .changed, items: 2, unsent: 0), "Libreta agrega lo que le falte")
    }

    // MARK: EPUB paginator (review round 2: the cover chapter and the page after a rotation)
    // iPadOS only: the macOS logic tests run without a host app, and WebKit needs one (the paginator is shared).
    #if os(iOS)

    private func paginatorWebView(_ html: String, size: CGSize) throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let js = try XCTUnwrap(EPUBWebController.paginatorSource)
        config.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                                                in: EPUBWebController.world))
        config.userContentController.addUserScript(WKUserScript(source: EPUBWebController.layoutFixes, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: EPUBWebController.world))
        let web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        EPUBWebController.prepare(web)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1400, height: 1400))
        window.addSubview(web)
        window.isHidden = false
        hold = window
        let loaded = expectation(description: "loaded")
        let probe = NavProbe { loaded.fulfill() }
        web.navigationDelegate = probe
        nav = probe
        web.loadHTMLString(html, baseURL: nil)
        wait(for: [loaded], timeout: 20)
        return web
    }

    private var hold: AnyObject?
    private var nav: NavProbe?

    private final class NavProbe: NSObject, WKNavigationDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    }

    private func js(_ web: WKWebView, _ code: String, _ args: [String: Any] = [:]) -> Any? {
        var out: Any?
        let e = expectation(description: "js")
        web.callAsyncJavaScript(code, arguments: args, in: nil, in: EPUBWebController.world) { r in
            if case .success(let v) = r { out = v }
            e.fulfill()
        }
        wait(for: [e], timeout: 20)
        return out
    }

    private func setup(_ web: WKWebView, _ size: CGSize, columns: Int) -> [String: Any] {
        web.frame = CGRect(origin: .zero, size: size)
        let s: [String: Any] = ["width": Double(size.width), "height": Double(size.height), "margin": 48, "fontSize": 18,
                                "typeface": "serif", "theme": "white", "columns": columns, "fixed": false, "lang": "es"]
        // The app's own setup (it waits for the viewport to take the new frame: review round 3, this test was flaky).
        return js(web, EPUBWebController.setupScript, ["s": s]) as? [String: Any] ?? [:]
    }

    func test_epubCoverChapter_imageStaysOnTheFirstPage() throws {
        let png = Fixtures.png().base64EncodedString()
        // A publisher's cover page: a figure (with its default margins) around an image wider and taller than the page.
        let html = """
        <html><head><style>img{width:100%}</style></head><body><figure data-type="cover"><img src="data:image/png;base64,\(png)" \
        alt="Cubierta" width="1600" height="2400"/></figure></body></html>
        """
        let web = try paginatorWebView(html, size: CGSize(width: 772, height: 1050))
        for (size, cols) in [(CGSize(width: 772, height: 1050), 1), (CGSize(width: 1132, height: 700), 2), (CGSize(width: 460, height: 700), 1)] {
            let r = setup(web, size, columns: cols)
            XCTAssertEqual(r["pages"] as? Int, 1, "the cover chapter takes more than one page at \(size): \(r)")
            let rect = js(web, "var q = document.images[0].getBoundingClientRect(); return [q.left, q.top, q.width, q.height]") as? [Double] ?? []
            XCTAssertEqual(rect.count, 4)
            guard rect.count == 4 else { continue }
            XCTAssertGreaterThanOrEqual(rect[0], 0, "the cover is not on the first page at \(size): \(rect)")
            XCTAssertLessThan(rect[0] + rect[2], Double(size.width) / Double(cols) + 1, "the cover went to the second column at \(size): \(rect)")
            XCTAssertGreaterThan(rect[3], Double(size.height) * 0.6, "the cover is tiny at \(size): \(rect)")
            // The box may be wider than the picture: object-fit: contain draws it at its own ratio.
            let fit = js(web, "return getComputedStyle(document.images[0]).objectFit") as? String
            XCTAssertTrue(abs(rect[2] / rect[3] - 1600.0 / 2400.0) < 0.02 || fit == "contain", "the cover is distorted at \(size): \(rect) \(fit ?? "")")
        }
    }

    func test_epubSVGCover_keepsItsRatio() throws {
        let png = Fixtures.png().base64EncodedString()
        let html = """
        <html><body><div class="cover"><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" \
        width="100%" height="100%" viewBox="0 0 600 900" preserveAspectRatio="none"><image width="600" height="900" \
        xlink:href="data:image/png;base64,\(png)"/></svg></div></body></html>
        """
        let web = try paginatorWebView(html, size: CGSize(width: 772, height: 600))
        let r = setup(web, CGSize(width: 772, height: 600), columns: 1)
        XCTAssertEqual(r["pages"] as? Int, 1, "\(r)")
        XCTAssertEqual(js(web, "return document.querySelector('svg').getAttribute('preserveAspectRatio')") as? String, "xMidYMid meet")
        let rect = js(web, "var q = document.querySelector('svg image').getBoundingClientRect(); return [q.left, q.top, q.width, q.height]") as? [Double] ?? []
        XCTAssertEqual(rect.count, 4)
        if rect.count == 4 {
            XCTAssertEqual(rect[2] / rect[3], 600.0 / 900.0, accuracy: 0.02, "the SVG cover is squashed: \(rect)")
            XCTAssertLessThanOrEqual(rect[1] + rect[3], 600 - 48 + 1, "the SVG cover runs past the page: \(rect)")
        }
    }

    func test_epubLastPageOfAChapter_isNotShiftedSideways() throws {
        // A short chapter (a copyright page) whose last page is partly empty, after a rotation to portrait.
        let para = (0..<28).map { "<p>Línea \($0): camino agua noche historia lectura montaña otoño ciudad tiempo libro palabra mundo.</p>" }
        let web = try paginatorWebView("<html><body>\(para.joined())</body></html>", size: CGSize(width: 1132, height: 700))
        _ = setup(web, CGSize(width: 1132, height: 700), columns: 2)
        for size in [CGSize(width: 772, height: 1050), CGSize(width: 772, height: 600), CGSize(width: 1132, height: 700)] {
            let r = setup(web, size, columns: size.width > 1000 ? 2 : 1)
            let n = r["pages"] as? Int ?? 0
            XCTAssertGreaterThanOrEqual(n, 1)
            _ = js(web, "return window.LecturasPaginator.goTo(\(n - 1))")
            let v = js(web, """
            var minL = 1e9, w = \(Double(size.width));
            document.querySelectorAll('p').forEach(function (p) {
              Array.prototype.forEach.call(p.getClientRects(), function (q) { if (q.right > 0 && q.left < w) { minL = Math.min(minL, q.left); } });
            });
            return [minL, window.scrollX];
            """) as? [Double] ?? []
            XCTAssertEqual(v.count, 2)
            guard v.count == 2 else { continue }
            XCTAssertEqual(v[0], 48, accuracy: 3, "the last page (\(n)) is shifted at \(size): \(v)")
            XCTAssertEqual(v[1], Double(n - 1) * Double(size.width), accuracy: 1, "scroll at \(size): \(v)")
        }
    }

    func test_epubResize_keepsTheColumnsAlignedAfterATurn() throws {
        let para = (0..<60).map { "<p>Párrafo \($0): camino agua noche historia lectura montaña otoño ciudad tiempo libro palabra mundo camino agua noche historia.</p>" }
        let web = try paginatorWebView("<html><body><h1>Capítulo</h1>\(para.joined())</body></html>", size: CGSize(width: 1132, height: 700))
        _ = setup(web, CGSize(width: 1132, height: 700), columns: 2)
        _ = js(web, "return window.LecturasPaginator.goTo(1)")
        // Rotate to portrait, then turn a page.
        let r = setup(web, CGSize(width: 772, height: 1050), columns: 1)
        XCTAssertGreaterThan(r["pages"] as? Int ?? 0, 2)
        _ = js(web, "return window.LecturasPaginator.goTo(2)")
        let insets = js(web, """
        var minL = 1e9, maxR = -1e9, w = 772;
        document.querySelectorAll('p').forEach(function (p) {
          Array.prototype.forEach.call(p.getClientRects(), function (q) {
            if (q.right > 0 && q.left < w) { minL = Math.min(minL, q.left); maxR = Math.max(maxR, q.right); }
          });
        });
        return [minL, w - maxR, window.scrollX, (window.visualViewport ? window.visualViewport.scale : 1)];
        """) as? [Double] ?? []
        XCTAssertEqual(insets.count, 4)
        guard insets.count == 4 else { return }
        XCTAssertEqual(insets[0], 48, accuracy: 3, "left margin after the rotation: \(insets)")
        XCTAssertEqual(insets[1], 48, accuracy: 3, "right margin after the rotation: \(insets)")
        XCTAssertEqual(insets[2], 2 * 772, accuracy: 1, "scroll position: \(insets)")
        XCTAssertEqual(insets[3], 1, accuracy: 0.001, "the page is zoomed: \(insets)")
    }
    #endif
}
