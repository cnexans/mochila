import Foundation
import LienzoCore
import SwiftUI
import XCTest

/// CA6 rendering structure: what the cards layer renders (`CardRenderState`) changes only when the visible
/// area leaves it, tiles group overlapping cards, the zoom buckets of media cards, the single hover tracker,
/// and the conversion of hosted-content gesture locations.
@MainActor
final class CanvasRenderingTests: XCTestCase {
    private let size = CGSize(width: 1280, height: 820)

    // MARK: CardRenderState

    func testRenderedRectCoversTheVisibleAreaAfterEveryStep() {
        var state = CardRenderState.empty
        var viewport = Viewport(offset: .zero, scale: 1)
        let steps: [(Viewport) -> Viewport] = [
            { var v = $0; v.pan(by: CGSize(width: -400, height: 0)); return v },
            { var v = $0; v.pan(by: CGSize(width: 0, height: -300)); return v },
            { Viewport(offset: $0.offset, scale: $0.scale / 1.25) },
            { Viewport(offset: $0.offset, scale: $0.scale / 1.25) },
            { Viewport(offset: $0.offset, scale: $0.scale * 1.25) },
            { var v = $0; v.pan(by: CGSize(width: 2500, height: 2500)); return v },
        ]
        for _ in 0..<5 {
            for step in steps {
                viewport = step(viewport)
                state = CardRenderState.next(after: state, viewport: viewport, canvasSize: size, recenter: false)
                XCTAssertTrue(state.cullRect.contains(viewport.visibleWorldRect(in: size)), "\(viewport)")
            }
        }
    }

    func testSmallPansAndZoomStepsKeepTheRenderedRect() {
        var viewport = Viewport(offset: CGPoint(x: 100, y: 50), scale: 1)
        let first = CardRenderState.next(after: .empty, viewport: viewport, canvasSize: size, recenter: false)
        var state = first
        // A whole pan sequence of the CA6 test (each step ≤ 400 pt) and a ⌘− step stay inside the margin.
        for delta in [CGSize(width: -400, height: 0), CGSize(width: 0, height: -300), CGSize(width: 400, height: 0),
                      CGSize(width: 0, height: 300)] {
            viewport.pan(by: delta)
            state = CardRenderState.next(after: state, viewport: viewport, canvasSize: size, recenter: false)
            XCTAssertEqual(state.cullRect, first.cullRect)
        }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        viewport.zoom(by: 1 / 1.25, around: center)
        state = CardRenderState.next(after: state, viewport: viewport, canvasSize: size, recenter: false)
        XCTAssertEqual(state.cullRect, first.cullRect)
    }

    func testRecenteringReplacesAnOffCenterOrOversizedRect() {
        var viewport = Viewport(offset: .zero, scale: 1)
        let first = CardRenderState.next(after: .empty, viewport: viewport, canvasSize: size, recenter: false)
        viewport.pan(by: CGSize(width: -700, height: 0))
        let moved = CardRenderState.next(after: first, viewport: viewport, canvasSize: size, recenter: false)
        XCTAssertEqual(moved.cullRect, first.cullRect, "still inside: kept while moving")
        let settled = CardRenderState.next(after: moved, viewport: viewport, canvasSize: size, recenter: true)
        XCTAssertNotEqual(settled.cullRect, first.cullRect, "less than half the margin left: re-centered once still")

        // Zoomed far in, the old rect is much larger than needed: re-centered (fewer cards) once still.
        let zoomed = Viewport(offset: viewport.offset, scale: 4)
        let kept = CardRenderState.next(after: settled, viewport: zoomed, canvasSize: size, recenter: false)
        XCTAssertEqual(kept.cullRect, settled.cullRect)
        let small = CardRenderState.next(after: kept, viewport: zoomed, canvasSize: size, recenter: true)
        XCTAssertLessThan(small.cullRect.width, kept.cullRect.width / 2)
    }

    func testLevelOfDetailAndMediaScaleFollowTheZoom() {
        let far = CardRenderState.next(after: .empty, viewport: Viewport(offset: .zero, scale: 0.3), canvasSize: size, recenter: false)
        XCTAssertTrue(far.lod)
        XCTAssertEqual(far.mediaScale, 0.5)
        let near = CardRenderState.next(after: far, viewport: Viewport(offset: .zero, scale: 1.3), canvasSize: size, recenter: false)
        XCTAssertFalse(near.lod)
        XCTAssertEqual(near.mediaScale, 2)
        // No canvas size yet: nothing is rendered.
        XCTAssertEqual(CardRenderState.next(after: .empty, viewport: Viewport(), canvasSize: .zero, recenter: false), .empty)
    }

    func testCanvasModelUpdatesTheRenderStateOnlyWhenNeeded() {
        let canvas = CanvasModel()
        canvas.canvasSize = size
        let first = canvas.cardRender
        XCTAssertFalse(first.cullRect.isNull)
        canvas.viewport = Viewport(offset: CGPoint(x: -40, y: -30), scale: 1)
        XCTAssertEqual(canvas.cardRender, first)
        canvas.viewport = Viewport(offset: CGPoint(x: -5000, y: -30), scale: 1)
        XCTAssertNotEqual(canvas.cardRender, first)
        XCTAssertTrue(canvas.cardRender.cullRect.contains(canvas.viewport.visibleWorldRect(in: size)))
    }

    func testMediaScaleBuckets() {
        XCTAssertEqual(CardScale.media(0.1), 0.25)
        XCTAssertEqual(CardScale.media(0.3), 0.5)
        XCTAssertEqual(CardScale.media(0.5), 0.5)
        XCTAssertEqual(CardScale.media(0.9), 1)
        XCTAssertEqual(CardScale.media(1), 1)
        XCTAssertEqual(CardScale.media(1.01), 2)
        XCTAssertEqual(CardScale.media(8), 2)
    }

    // MARK: Tiles

    func testTilesGroupOverlappingCardsAndColumnsAndKeepDrawOrder() {
        let frames: [String: CGRect] = [
            "a": CGRect(x: 0, y: 0, width: 200, height: 100),
            "b": CGRect(x: 150, y: 50, width: 200, height: 100), // overlaps a
            "c": CGRect(x: 600, y: 600, width: 200, height: 100), // far away
            "col": CGRect(x: 1100, y: 0, width: 260, height: 400),
            "k1": CGRect(x: 1110, y: 40, width: 240, height: 80),
            "k2": CGRect(x: 1110, y: 130, width: 240, height: 80),
            // Touches the far side of "b" through a chain that crosses a tile border.
            "d": CGRect(x: 345, y: 140, width: 300, height: 100),
        ]
        let order = ["a", "b", "c", "col", "k1", "k2", "d"]
        let tiles = CardTile.group(drawOrder: order, frames: frames, columnOf: ["k1": "col", "k2": "col"])
        func tile(of id: String) -> CardTile? { tiles.first { $0.ids.contains(id) } }
        XCTAssertEqual(tile(of: "a"), tile(of: "b"))
        XCTAssertEqual(tile(of: "a"), tile(of: "d"), "overlap is transitive")
        XCTAssertEqual(tile(of: "col")?.ids, ["col", "k1", "k2"])
        XCTAssertNotEqual(tile(of: "a"), tile(of: "c"))
        XCTAssertEqual(tiles.flatMap(\.ids).sorted(), order.sorted(), "every card in exactly one tile")
        for t in tiles {
            XCTAssertEqual(t.ids, order.filter { t.ids.contains($0) }, "draw order inside a tile")
            for id in t.ids { XCTAssertTrue(t.bounds.contains(frames[id]!)) }
        }
        // Cards of different tiles never overlap, so tiles can be drawn in any order.
        for (i, t) in tiles.enumerated() {
            for u in tiles[(i + 1)...] {
                for x in t.ids {
                    for y in u.ids { XCTAssertFalse(frames[x]!.intersects(frames[y]!), "\(x) / \(y)") }
                }
            }
        }
        // Deterministic.
        XCTAssertEqual(tiles, CardTile.group(drawOrder: order, frames: frames, columnOf: ["k1": "col", "k2": "col"]))
    }

    // MARK: Hover and gesture coordinates

    func testHoverTracksTheTopmostCardAndKeepsItOverTheConnectDot() throws {
        let harness = try AppHarness(canvasSize: size)
        defer { harness.tearDown() }
        let board = try harness.makeBoard()
        harness.open(board)
        let below = try harness.addNote("Abajo", on: board, at: CGPoint(x: 0, y: 0))
        let above = try harness.addNote("Arriba", on: board, at: CGPoint(x: 100, y: 20))
        let app = harness.app
        app.canvas.viewport = Viewport(offset: CGPoint(x: 50, y: 50), scale: 1)
        let frameAbove = try XCTUnwrap(app.displayFrame(above.id))
        let frameBelow = try XCTUnwrap(app.displayFrame(below.id))

        app.canvasHovered(at: harness.screen(CGPoint(x: frameBelow.minX + 5, y: frameBelow.minY + 5)))
        XCTAssertEqual(app.canvas.hoveredCardId, below.id)
        app.canvasHovered(at: harness.screen(CGPoint(x: frameAbove.midX, y: frameAbove.midY)))
        XCTAssertEqual(app.canvas.hoveredCardId, above.id, "topmost card")
        // Just right of the card, where its connect dot sticks out: still hovered.
        app.canvasHovered(at: harness.screen(CGPoint(x: frameAbove.maxX + 10, y: frameAbove.midY)))
        XCTAssertEqual(app.canvas.hoveredCardId, above.id)
        app.canvasHovered(at: harness.screen(CGPoint(x: frameAbove.maxX + 200, y: frameAbove.midY)))
        XCTAssertNil(app.canvas.hoveredCardId)
        app.canvasHovered(at: harness.screen(CGPoint(x: frameAbove.midX, y: frameAbove.midY)))
        app.canvasHovered(at: nil)
        XCTAssertNil(app.canvas.hoveredCardId)
    }

    func testCanvasPointConverterMapsDragLocationsAndTranslations() {
        // Hosted content at world origin (-1000, -500) on a canvas zoomed ×2 and panned by (30, 40).
        let viewport = Viewport(offset: CGPoint(x: 30, y: 40), scale: 2)
        let origin = CGPoint(x: -1000, y: -500)
        let converter = CanvasPointConverter { point in
            viewport.toScreen(CGPoint(x: point.x + origin.x, y: point.y + origin.y))
        }
        let hosted = CGPoint(x: 1010, y: 520) // world (10, 20)
        XCTAssertEqual(converter(hosted), CGPoint(x: 50, y: 80))
        XCTAssertEqual(CanvasPointConverter.identity(hosted), hosted)
    }
}

/// The image URL path of paste / drop (`AppModel.downloadImage`): through the previewer's transport, capped
/// at `LinkPreviewer.maxImageBytes`, redirects followed, nothing when the network is off.
final class ImageURLDownloadTests: XCTestCase {
    /// Answers from a table of URL → response and records the requests.
    final class StubTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let responses: [String: HTTPResponse]
        private var _requests: [HTTPRequest] = []
        var requests: [HTTPRequest] { lock.withLock { _requests } }

        init(_ responses: [String: HTTPResponse]) { self.responses = responses }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            lock.withLock { _requests.append(request) }
            guard let response = responses[request.url] else { throw HTTPTransportError("no stub for \(request.url)") }
            // Like the real transports: the body is cut at maxBytes and flagged.
            if response.body.count > request.maxBytes {
                return HTTPResponse(status: response.status, headers: response.headers,
                                    body: response.body.prefix(request.maxBytes), truncated: true)
            }
            return response
        }
    }

    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 64)

    func testFollowsRedirectsWithTheImageCapAndAnEphemeralTransport() async throws {
        let stub = StubTransport([
            "https://example.com/foto.png": HTTPResponse(status: 302, headers: ["Location": "/cdn/foto-final.png"]),
            "https://example.com/cdn/foto-final.png": HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: Self.png),
        ])
        let image = await AppModel.downloadImage("https://example.com/foto.png", previewer: LinkPreviewer(transport: stub))
        let downloaded = try XCTUnwrap(image)
        XCTAssertEqual(downloaded.data, Self.png)
        XCTAssertEqual(downloaded.name, "foto-final.png")
        XCTAssertEqual(downloaded.mime, "image/png")
        XCTAssertEqual(stub.requests.map(\.url), ["https://example.com/foto.png", "https://example.com/cdn/foto-final.png"])
        for request in stub.requests {
            XCTAssertEqual(request.maxBytes, LinkPreviewer.maxImageBytes)
            XCTAssertEqual(request.accept, LinkPreviewer.acceptImage)
            XCTAssertLessThanOrEqual(request.timeout, 8)
            XCTAssertFalse(request.allowPrivateNetwork, "a public URL must not reach private addresses")
        }
    }

    func testImagesLargerThanTheCapAreNotDownloaded() async {
        let big = Self.png + Data(repeating: 1, count: LinkPreviewer.maxImageBytes)
        let stub = StubTransport(["https://example.com/grande.jpg": HTTPResponse(status: 200, body: big)])
        let image = await AppModel.downloadImage("https://example.com/grande.jpg", previewer: LinkPreviewer(transport: stub))
        XCTAssertNil(image)
    }

    func testErrorsAndDisabledNetworkGiveNothing() async {
        let stub = StubTransport(["https://example.com/no.png": HTTPResponse(status: 404)])
        let missing = await AppModel.downloadImage("https://example.com/no.png", previewer: LinkPreviewer(transport: stub))
        XCTAssertNil(missing)
        let off = StubTransport(["https://example.com/foto.png": HTTPResponse(status: 200, body: Self.png)])
        let disabled = await AppModel.downloadImage("https://example.com/foto.png", previewer: LinkPreviewer(isEnabled: false, transport: off))
        XCTAssertNil(disabled)
        XCTAssertTrue(off.requests.isEmpty)
        // Endless redirects stop.
        let loop = StubTransport(["https://example.com/a.png": HTTPResponse(status: 301, headers: ["Location": "https://example.com/a.png"])])
        let looped = await AppModel.downloadImage("https://example.com/a.png", previewer: LinkPreviewer(transport: loop))
        XCTAssertNil(looped)
        XCTAssertEqual(loop.requests.count, LinkPreviewer.maxRedirects + 1)
    }
}
