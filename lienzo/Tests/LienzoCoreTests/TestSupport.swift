import XCTest
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@testable import LienzoCore

/// Base class: every test gets a fresh temporary library (never the user's real one).
class LienzoTestCase: XCTestCase {
    var home: URL!
    var store: LienzoStore!

    let agent = "agent:test"
    let user = Actor.user

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-tests-\(UUID().uuidString)", isDirectory: true)
        store = try LienzoStore(home: home)
        store.postsNotifications = false
    }

    override func tearDownWithError() throws {
        store = nil
        if let home { try? FileManager.default.removeItem(at: home) }
        try super.tearDownWithError()
    }

    /// Opens a second store on the same library.
    func secondStore() throws -> LienzoStore {
        let s = try LienzoStore(home: home)
        s.postsNotifications = false
        return s
    }

    @discardableResult
    func makeBoard(_ title: String, parent: String? = nil, actor: String? = nil) throws -> Board {
        try store.write(actor: actor ?? user) { try $0.createBoard(title: title, parentId: parent) }.value.board
    }

    @discardableResult
    func note(_ board: String, _ text: String, at: (Double, Double)? = nil, actor: String? = nil, color: ItemColor? = nil) throws -> Item {
        let placement: Placement = at.map { .at(x: $0.0, y: $0.1) } ?? .auto
        return try store.write(actor: actor ?? user) { try $0.addNote(to: board, text: text, color: color, placement: placement) }.value
    }

    func assertLienzoError(_ code: LienzoErrorCode, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        do {
            try body()
            XCTFail("expected \(code.rawValue) error", file: file, line: line)
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, code, "unexpected error: \(e)", file: file, line: line)
        } catch {
            XCTFail("unexpected non-Lienzo error \(error)", file: file, line: line)
        }
    }

    /// PNG bytes of a solid `w`×`h` image.
    func pngData(width: Int, height: Int) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}
