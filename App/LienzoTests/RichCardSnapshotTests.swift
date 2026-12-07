import AppKit
import LienzoCore
import SwiftUI
import XCTest

/// Offscreen renders of the part-2 views (rich cards, pending placeholder, minimap, board map) in
/// light and dark appearance. Catches layout crashes; writes PNGs when `LIENZO_SNAPSHOT_DIR` is set.
@MainActor
final class RichCardSnapshotTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness(canvasSize: CGSize(width: 1100, height: 700))
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private func render<V: View>(_ view: V, size: CGSize, name: String, scheme: ColorScheme) throws -> NSImage {
        let content = view
            .frame(width: size.width, height: size.height)
            .background(Theme.canvasBackground)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage, "rendering \(name) failed")
        if let dir = ProcessInfo.processInfo.environment["LIENZO_SNAPSHOT_DIR"], !dir.isEmpty,
           let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(scheme == .dark ? "dark" : "light").png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url)
        }
        return image
    }

    func testRenderRichCardsInBothAppearances() async throws {
        let store = harness.store
        let board = try harness.makeBoard("Medios")
        let asset = try store.importAsset(data: makePNG(width: 320, height: 200), originalName: "foto.png")
        try store.write(actor: Actor.user) { w in
            let meta = LinkMetadata(url: "https://www.example.com/articulo", title: "Cómo lanzar un producto",
                                    summary: "Guía práctica para preparar el lanzamiento de un producto digital.",
                                    imageURL: nil, siteName: "Example Blog")
            try w.addLink(to: board.id, url: "https://www.example.com/articulo", metadata: meta, placement: .at(x: 20, y: 20))
            try w.addLink(to: board.id, url: "https://youtu.be/dQw4w9WgXcQ", title: "Charla de producto", placement: .at(x: 320, y: 20))
            try w.addImage(to: board.id, assetId: asset.id, placement: .at(x: 700, y: 20))
        }
        let app = harness.app
        harness.open(board)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        // Pre-decode the image so the render shows it.
        let imageItem = try XCTUnwrap(app.document.items.first { $0.kind == .image })
        let assetURL = try XCTUnwrap(app.document.images[imageItem.id]?.assetURL)
        let decoded = await ImagePipeline.shared.image(for: assetURL, maxPixel: ImagePipeline.pixelSize(forPoints: 240))
        XCTAssertNotNil(decoded)
        app.canvas.pendingCards = [PendingCard(id: UUID(), boardId: board.id, frame: CGRect(x: 20, y: 400, width: 260, height: 96),
                                               label: "example.com")]
        let layers = ZStack(alignment: .topLeading) {
            DotGridBackground(viewport: app.canvas.viewport)
            CanvasContentLayers()
            PendingCardsLayer()
        }
        .coordinateSpace(name: CanvasSpace.name)
        .environment(app)

        for scheme in [ColorScheme.light, .dark] {
            let image = try render(layers, size: app.canvas.canvasSize, name: "rich-cards", scheme: scheme)
            XCTAssertGreaterThan(image.size.width, 0)
        }
        XCTAssertEqual(app.document.items.map(\.kind).sorted { $0.rawValue < $1.rawValue }, [.image, .link, .video])
    }

    func testRenderMinimapAndBoardMap() throws {
        let store = harness.store
        let root = try harness.makeBoard("Raíz")
        let child = try harness.makeBoard("Hijo", parent: root.id)
        try store.write(actor: Actor.user) { w in
            for i in 0..<60 {
                try w.addNote(to: root.id, text: "Nota \(i)", color: ItemColor.allCases[i % 6],
                              placement: .at(x: Double(i % 10) * 260, y: Double(i / 10) * 160))
            }
            try w.addRef(to: child.id, targetBoardId: root.id)
        }
        let app = harness.app
        harness.open(root)
        app.canvas.viewport = Viewport(offset: CGPoint(x: -300, y: -100), scale: 0.8)
        let graph = try BoardGraph.load(from: store)
        XCTAssertEqual(graph.nodes.count, 2)
        for scheme in [ColorScheme.light, .dark] {
            _ = try render(MinimapView().environment(app), size: MinimapView.size, name: "minimap", scheme: scheme)
        }
    }
}
