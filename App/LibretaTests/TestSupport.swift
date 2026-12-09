import CoreGraphics
import Foundation
import ImageIO
import LibretaCore
import UniformTypeIdentifiers
import XCTest

/// A throwaway library (never the user's): removed when the test ends.
@MainActor
final class TempLibrary {
    let root: URL
    let store: LibretaStore
    let render: RenderService

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-app-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try LibretaStore(location: LibraryLocation(root: root))
        render = RenderService(store: store)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A notebook with `pages` pages of `paper`, opened in an editor model with non-persisted tools.
    func editor(pages: Int = 1, paper: PaperSpec = .default, tools: ToolState = ToolState(defaults: nil)) throws -> EditorModel {
        let nb = try store.createNotebook(title: "Prueba", paper: paper)
        let model = try EditorModel(store: store, notebookId: nb.id, tools: tools, render: render, sessionId: "tests")
        for _ in 1..<max(pages, 1) { model.addPage(after: model.pages.last?.id) }
        model.goToPage(0, animated: false)
        return model
    }
}

enum Fixtures {
    /// A horizontal stroke from (x0, y) to (x1, y).
    static func line(_ x0: Double, _ x1: Double, y: Double, steps: Int = 20) -> [StrokePoint] {
        (0...steps).map { i in
            StrokePoint(x: x0 + (x1 - x0) * Double(i) / Double(steps), y: y, time: Double(i) * 8)
        }
    }

    static let style = StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 2)

    /// A solid-color PNG.
    static func png(width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat) = (0.9, 0.2, 0.2)) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    /// RGBA of the pixel at (x, y) (top-left origin) of `image`.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let i = (y * image.width + x) * 4
        return (p[i], p[i + 1], p[i + 2], p[i + 3])
    }
}

/// Records the canvas callbacks (the model talks to the canvas through `EditorCanvas`).
final class CanvasSpy: EditorCanvas {
    var pagesChanged = 0
    var contentChanged: [String] = []
    var selectionChanged = 0
    var scrolledTo: [Int] = []
    func pagesDidChange() { pagesChanged += 1 }
    func pageContentDidChange(_ pageId: String) { contentChanged.append(pageId) }
    func selectionDidChange() { selectionChanged += 1 }
    func scroll(toPage index: Int, animated: Bool) { scrolledTo.append(index) }
}
