import LecturasCore
import UIKit
import XCTest

final class OfflineRecognitionTests: XCTestCase {
    @MainActor
    func testReadScan() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 240))
        let image = renderer.image { c in
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 640, height: 240))
            ("Matrices y vectores" as NSString).draw(at: CGPoint(x: 30, y: 75),
                withAttributes: [.font: UIFont.systemFont(ofSize: 48), .foregroundColor: UIColor.black])
        }
        let text = OfflineOCR.read(try XCTUnwrap(image.cgImage))
        XCTAssertTrue(text.lowercased().contains("matrices"), text)
    }
}
