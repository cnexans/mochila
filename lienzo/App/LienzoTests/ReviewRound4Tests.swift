import LienzoCore
import WebKit
import XCTest

/// Review round 4: pasted file names stay notes, and the inline YouTube player reports its progress (CA2 waits for
/// `playing` instead of only finding the web view).
@MainActor
final class ReviewRound4Tests: XCTestCase {
    // MARK: Paste classification

    func testPastedFileNamesBecomeNotesNotLinks() {
        for name in ["README.md", "package.json", "node.js", "SKILL.md", "Info.plist", "config.yaml", "Lienzo.app"] {
            XCTAssertEqual(InsertPayload.classify(text: name), [.text(name)], name)
            XCTAssertFalse(PasteboardReader.isSingleURL(name), name)
        }
        // ⌥⌘V with a list of file names: one text payload (split into notes), never N link cards.
        XCTAssertEqual(InsertPayload.classify(text: "README.md\npackage.json"), [.text("README.md\npackage.json")])
        XCTAssertEqual(InsertPayload.classify(text: "claude.ai\nwww.lienzo.app"),
                       [.url("https://claude.ai"), .url("https://www.lienzo.app")])
    }

    // MARK: Player state

    private final class FakeMessage: WKScriptMessage {
        let payload: Any
        init(_ payload: Any) { self.payload = payload }
        override var body: Any { payload }
        override var name: String { "lienzo" }
    }

    func testPlayerPageReportsReadyAndPlayingAndErrors() {
        var failures: [Int] = []
        let coordinator = YouTubePlayerCoordinator { failures.append($0.code) }
        var states: [(String?, YouTubeEmbed.PlayerState?)] = []
        let token = NotificationCenter.default.addObserver(forName: YouTubeEmbed.stateDidChange, object: nil, queue: nil) { note in
            states.append((note.object as? String, note.userInfo?["state"] as? YouTubeEmbed.PlayerState))
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let controller = WKUserContentController()
        coordinator.userContentController(controller, didReceive: FakeMessage(["event": "ready", "videoId": "dQw4w9WgXcQ"]))
        coordinator.userContentController(controller, didReceive: FakeMessage(["event": "playing", "videoId": "dQw4w9WgXcQ"]))
        coordinator.userContentController(controller, didReceive: FakeMessage(["event": "loading", "videoId": "dQw4w9WgXcQ"]))
        coordinator.userContentController(controller, didReceive: FakeMessage(["event": "error", "code": 150, "videoId": "dQw4w9WgXcQ"]))
        XCTAssertEqual(states.map(\.0), ["dQw4w9WgXcQ", "dQw4w9WgXcQ"])
        XCTAssertEqual(states.map(\.1), [.ready, .playing])
        XCTAssertEqual(failures, [150])
    }

    func testPlayerPagePostsPlaybackWithItsVideoId() {
        let html = YouTubeEmbed.html(videoId: "dQw4w9WgXcQ")
        XCTAssertTrue(html.contains("onStateChange"), "the page must report playback")
        XCTAssertTrue(html.contains("post({ event: 'playing' })"))
        XCTAssertTrue(html.contains("message.videoId = 'dQw4w9WgXcQ'"))
    }
}

/// CA6: pan steps keep the culled rectangle (and so the rendered cards) unless they cross a grid line.
final class CardCullingTests: XCTestCase {
    private let size = CGSize(width: 1280, height: 820)
    private let margin: CGFloat = 240

    func testCullRectCoversTheViewportPlusHalfTheMargin() {
        for scale in [0.1, 0.4, 1, 1.25, 2.44, 4] as [CGFloat] {
            for offset in [CGPoint(x: 80, y: 80), CGPoint(x: -3210.5, y: 1777.25), CGPoint(x: 12, y: -999)] {
                let viewport = Viewport(offset: offset, scale: scale)
                let rect = CardCulling.rect(viewport: viewport, canvasSize: size, margin: margin)
                let needed = viewport.visibleWorldRect(in: size).insetBy(dx: -margin / 2 / scale, dy: -margin / 2 / scale)
                XCTAssertTrue(rect.insetBy(dx: -0.001, dy: -0.001).contains(needed), "scale \(scale) offset \(offset)")
                // Bounded: at most one grid step (≤ the full margin) beyond what is needed on each side.
                XCTAssertLessThanOrEqual(rect.width, needed.width + 2 * 2 * margin / 2 / scale + 0.001)
            }
        }
    }

    func testSmallPansKeepTheSameRect() {
        var viewport = Viewport(offset: CGPoint(x: 0, y: 0), scale: 1)
        let first = CardCulling.rect(viewport: viewport, canvasSize: size, margin: margin)
        var changes = 0
        var last = first
        for _ in 0..<100 {
            viewport.pan(by: CGSize(width: -4, height: -3))
            let rect = CardCulling.rect(viewport: viewport, canvasSize: size, margin: margin)
            if rect != last { changes += 1; last = rect }
        }
        // 400 × 300 pt of pan with a 128-pt grid: each of the four edges crosses at most 4 grid lines,
        // so a handful of changes instead of one per step.
        XCTAssertGreaterThan(changes, 0)
        XCTAssertLessThanOrEqual(changes, 16)
    }
}
