import XCTest
import Foundation
import CoreGraphics
import ImageIO
@_spi(Lecturas) @testable import LibretaCore

/// A clock tests can move: starts at 2026-12-01 00:00 UTC, advances 1 ms per reading, `advance` jumps.
final class ManualClock: @unchecked Sendable {
    private var value: Int64
    private let lock = NSLock()
    init(start: Int64 = 1_795_996_800_000) { value = start }
    func next() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
    func advance(days: Int64) { advance(ms: days * millisecondsPerDay) }
    func advance(ms: Int64) {
        lock.lock(); defer { lock.unlock() }
        value += ms
    }
    var clock: LibretaClock { LibretaClock { [self] in self.next() } }
}

/// Base class: every test gets a fresh temporary library (never the user's real one) and a manual clock.
class LibretaTestCase: XCTestCase {
    var home: URL!
    var store: LibretaStore!
    var clock: ManualClock!

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-tests-\(UUID().uuidString)", isDirectory: true)
        clock = ManualClock()
        store = try LibretaStore(home: home, clock: clock.clock)
    }

    override func tearDownWithError() throws {
        store = nil
        if let home { try? FileManager.default.removeItem(at: home) }
        try super.tearDownWithError()
    }

    func reopen() throws -> LibretaStore { try LibretaStore(home: home, clock: clock.clock) }

    @discardableResult
    func makeNotebook(_ title: String = "Apuntes", folder: String? = nil, paper: PaperSpec = .default) throws -> Notebook {
        try store.createNotebook(title: title, folderId: folder, paper: paper)
    }

    func firstPage(_ n: Notebook) throws -> Page { try store.pages(notebookId: n.id)[0] }

    func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, count: Int = 10, pressure: Double? = 0.5) -> [StrokePoint] {
        (0..<count).map { i in
            let t = Double(i) / Double(max(count - 1, 1))
            return StrokePoint(x: x0 + (x1 - x0) * t, y: y0 + (y1 - y0) * t, pressure: pressure, tilt: 10, azimuth: 45, time: Double(i) * 8)
        }
    }

    func stroke(_ x0: Double = 10, _ y0: Double = 10, _ x1: Double = 100, _ y1: Double = 50,
                tool: InkTool = .ballpoint, color: String = "#1C1C1EFF", width: Double = 1.4) throws -> ElementContent {
        try .stroke(StrokeStyle(tool: tool, color: color, width: width), points: line(x0, y0, x1, y1))
    }

    func text(_ markdown: String, at x: Double = 50, _ y: Double = 50) -> ElementContent {
        .text(TextData(frame: Rect(x: x, y: y, w: 200, h: 60), markdown: markdown))
    }

    func assertIntegrity(_ s: LibretaStore? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let st = s ?? store!
        XCTAssertEqual(try st.integrityCheck(), "ok", file: file, line: line)
        XCTAssertEqual(try st.foreignKeyCheck(), [], file: file, line: line)
    }
}

/// Image fixtures made with ImageIO.
enum TestImages {
    static func make(width: Int, height: Int, alpha: Bool = false, type: String = "public.png",
                     orientation: Int? = nil, quality: Double = 0.9) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: info)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: alpha ? 0.5 : 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: max(1, width / 4), height: max(1, height / 4)))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, type as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        precondition(CGImageDestinationFinalize(dest))
        return out as Data
    }

    /// A one-page PDF drawn with CoreGraphics.
    static func pdf(pages: Int = 1, size: CGSize = CGSize(width: 300, height: 400)) -> Data {
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = CGDataConsumer(data: out as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 20, y: 20, width: 50, height: 50))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out as Data
    }

    /// A valid 1-bit grayscale PNG of `width`×`height` zero pixels: a few KB declaring a huge image (never decode it).
    static func declaredPNG(width: UInt32, height: UInt32) -> Data {
        func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let t = Array(type.utf8)
            return be(UInt32(body.count)) + t + body + be(crc32(t + body))
        }
        let ihdr = be(width) + be(height) + [1, 0, 0, 0, 0]
        let raw = Data(count: Int(height) * (1 + (Int(width) + 7) / 8))
        let deflated = try! (raw as NSData).compressed(using: .zlib) as Data // raw deflate
        // zlib wrapper: header, deflate stream, adler32 of the raw bytes (all zero: a = 1, b = count mod 65521).
        let b = UInt32(raw.count % 65521)
        let idat: [UInt8] = [0x78, 0x9C] + [UInt8](deflated) + be(b << 16 | 1)
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", ihdr) + chunk("IDAT", idat) + chunk("IEND", []))
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        }
        return c ^ 0xFFFF_FFFF
    }
}
