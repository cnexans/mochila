import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Core timings behind docs/SPEC.md acceptance 12 (run by scripts/perf.sh; budgets are generous for debug builds
/// and loaded CI machines, the real budgets are checked on release builds by the apps' perf runs).
final class PerformanceTests: LibretaTestCase {
    func time(_ name: String, _ body: () throws -> Void) rethrows -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        try body()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        print(String(format: "[perf] %@: %.1f ms", name, ms))
        return ms
    }

    func test_300PageNotebook_opensFast() throws {
        let n = try makeNotebook("Tesis")
        try store.write {
            for _ in 0..<299 { try store.addPage(notebookId: n.id) }
        }
        let reopened = try reopen()
        let ms = try time("open 300-page notebook (fresh store: notebook + pages + first page elements)") {
            _ = try reopened.requireNotebook(n.id)
            let pages = try reopened.pages(notebookId: n.id)
            XCTAssertEqual(pages.count, 300)
            _ = try reopened.elements(pageId: pages[0].id)
        }
        XCTAssertLessThan(ms, 1000)
        let listMs = try time("library list") { _ = try reopened.notebooks() }
        XCTAssertLessThan(listMs, 500)
    }

    func test_2000StrokePage_loadsAndDecodesFast() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        var rng = SystemRandomNumberGenerator()
        let contents: [ElementContent] = try (0..<2000).map { _ in
            let x = Double.random(in: 0...500, using: &rng), y = Double.random(in: 0...800, using: &rng)
            let pts = (0..<40).map { i in StrokePoint(x: x + Double(i) * 1.5, y: y + sin(Double(i) / 4) * 6,
                                                     pressure: 0.5, tilt: 30, azimuth: 90, time: Double(i) * 8) }
            return try .stroke(StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 1.4), points: pts)
        }
        let writeMs = try time("write 2000 strokes in one transaction") { try store.addElements(contents, pageId: p.id) }
        XCTAssertLessThan(writeMs, 5000)
        let reopened = try reopen()
        var loaded: [Element] = []
        let loadMs = try time("load 2000-stroke page") { loaded = try reopened.elements(pageId: p.id) }
        XCTAssertEqual(loaded.count, 2000)
        XCTAssertLessThan(loadMs, 1000)
        let decodeMs = try time("decode 80000 points") {
            var total = 0
            for e in loaded { total += try e.content.strokePoints()?.count ?? 0 }
            XCTAssertEqual(total, 80000)
        }
        XCTAssertLessThan(decodeMs, 1000)
        let cullMs = try time("100 viewport culling queries") {
            for i in 0..<100 {
                _ = try reopened.elements(pageId: p.id, intersecting: Rect(x: Double(i % 10) * 50, y: Double(i / 10) * 80, w: 200, h: 200))
            }
        }
        XCTAssertLessThan(cullMs, 2000)
    }
}
