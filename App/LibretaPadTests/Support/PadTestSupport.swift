import CoreGraphics
import Foundation
import ImageIO
import LibretaCore
import UniformTypeIdentifiers
import XCTest

/// A throwaway library (never the user's) in the test process's temporary directory; removed when the test ends.
@MainActor
final class PadTempLibrary {
    let root: URL
    let store: LibretaStore
    let render: RenderService

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-pad-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try LibretaStore(location: LibraryLocation(root: root))
        render = RenderService(store: store)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func editor(title: String = "Prueba", paper: PaperSpec = .default) throws -> EditorModel {
        let nb = try store.createNotebook(title: title, paper: paper)
        return try EditorModel(store: store, notebookId: nb.id, tools: ToolState(defaults: nil), render: render, sessionId: "pad-tests")
    }
}

/// Files of the test bundle and of the repository.
enum PadTestFiles {
    final class Marker {}
    static var bundle: Bundle { Bundle(for: Marker.self) }

    static func resource(_ name: String, _ ext: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        guard let url = bundle.url(forResource: name, withExtension: ext) else {
            XCTFail("missing test resource \(name).\(ext)", file: file, line: line)
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    /// App/ (the sources are on this Mac: the simulator's processes share its file system).
    static var appRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A solid-color PNG with a white square in the middle.
    static func png(width: Int, height: Int) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}
