import LecturasCore
@_spi(Lecturas) import LibretaCore
import Network
import XCTest

/// CA9 on iPad (review round 3: the network guard only ran on the Mac). The simulator shares the host's loopback, so
/// the test runner listens on 127.0.0.1 and serves as a canary: a hostile EPUB points images, a style sheet, a frame
/// and a link at it, and a PDF links to it; the app opens both, turns pages and follows the link's menu. Not one
/// connection may reach the listener. (The DYLD guard of the Mac runs cannot be injected into a simulator app.)
@MainActor
final class PadNetworkUITests: PadUITestCase {
    private final class Canary: @unchecked Sendable {
        let listener: NWListener
        private let lock = NSLock()
        private var count = 0
        var connections: Int { lock.lock(); defer { lock.unlock() }; return count }

        init() throws {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                self.lock.lock(); self.count += 1; self.lock.unlock()
                c.cancel()
            }
        }

        func start() -> UInt16? {
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { s in if case .ready = s { ready.signal() } }
            listener.start(queue: .global())
            _ = ready.wait(timeout: .now() + 5)
            return listener.port?.rawValue
        }
    }

    func test_CA9_noConnectionReachesALoopbackCanary() throws {
        let canary = try Canary()
        let port = try XCTUnwrap(canary.start(), "the canary listener did not start")
        defer { canary.listener.cancel() }
        let base = "http://127.0.0.1:\(port)"
        let chapters = [
            "Imagen remota <img src=\"\(base)/img.png\"/> y estilo <link rel=\"stylesheet\" href=\"\(base)/s.css\"/>.",
            "Un marco <iframe src=\"\(base)/frame\"></iframe> y un <a href=\"\(base)/enlace\">enlace</a>.",
            "Fondo <span style=\"background:url(\(base)/bg.png)\">con fondo remoto</span> y <video src=\"\(base)/v.mp4\"></video>.",
        ]
        let url = shared.files.appendingPathComponent("canario.epub")
        try Fixtures.epub(at: url, title: "Canario de red", author: "Prueba", chapters: chapters)
        let epub = try XCTUnwrap(try shared.add([url], index: false).first)
        launch(book: epub.id)
        XCTAssertTrue(element(AXID.readerEPUB).waitForExistence(timeout: 30), "the EPUB did not open")
        for _ in 0..<3 {
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(canary.connections, 0, "the EPUB reader connected to the loopback canary")
        // A PDF too (its text, thumbnails and search run; PDFKit never fetches).
        let pdf = try shared.addPDF("Canario en PDF", pages: 4, extra: [2: "\(base)/pdf"])
        relaunch(book: "\(pdf.id)@1")
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        tap(AXID.readerTOC)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(canary.connections, 0, "the app connected to the loopback canary")
    }
}
