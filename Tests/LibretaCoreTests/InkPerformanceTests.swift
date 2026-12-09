import XCTest
import Foundation
@testable import LibretaCore

/// Ink timings (docs/SPEC.md "Ink"; budget: the outline of a 2000-point stroke in < 2 ms on a release build).
/// Release numbers: `swift test -c release -Xswiftc -enable-testing --filter InkPerformanceTests` (recorded in
/// docs/CORE_API.md "Ink"). Debug builds only check a generous budget.
final class InkPerformanceTests: XCTestCase {
    #if DEBUG
    static let outlineBudgetMs = 40.0
    static let build = "debug"
    #else
    static let outlineBudgetMs = 2.0
    static let build = "release"
    #endif

    /// A long handwriting-like stroke of exactly `n` samples (240 Hz, pressure, tilt).
    static func longStroke(_ n: Int) -> [StrokePoint] {
        (0..<n).map { i in
            let t = Double(i) / Double(n)
            return StrokePoint(x: 40 + 500 * t + 18 * sin(t * 2 * Double.pi * 40), y: 300 + 30 * sin(t * 2 * Double.pi * 7) + 14 * cos(t * 2 * Double.pi * 40),
                               pressure: 0.45 + 0.3 * sin(t * 50), tilt: 35 + 5 * sin(t * 9), azimuth: 120, time: Double(i) * 1000 / 240)
        }
    }

    func median(_ runs: Int, _ body: () -> Void) -> Double {
        var samples: [Double] = []
        for _ in 0..<runs {
            let t0 = DispatchTime.now().uptimeNanoseconds
            body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    func test_outlineOf2000PointStroke() {
        let pts = Self.longStroke(2000)
        for tool in InkTool.allCases {
            let style = StrokeStyle(tool: tool, color: "#1C1C1EFF", width: InkGeometry.widthPresets(for: tool)[1])
            var commands = 0
            _ = InkGeometry.outline(points: pts, style: style)
            let ms = median(31) { commands = InkGeometry.outline(points: pts, style: style).paths[0].commands.count }
            print(String(format: "[perf] ink outline 2000 points, %@ (%@): %.3f ms median, %d commands", tool.rawValue, Self.build, ms, commands))
            XCTAssertLessThan(ms, Self.outlineBudgetMs, tool.rawValue)
        }
    }

    func test_editingOperationsOnABusyPage() throws {
        // 2000 strokes of 40 points: lasso over a quarter of the page, precise erase swipe, transform of the selection.
        var elements: [Element] = []
        var rng = InkFixtureSynth.Rng(state: 5)
        for k in 0..<2000 {
            let x = 500 * rng.unit(), y = 800 * rng.unit()
            let pts = (0..<40).map { StrokePoint(x: x + Double($0) * 1.5, y: y + sin(Double($0) / 4) * 6, pressure: 0.5, time: Double($0) * 8) }
            let c = try ElementContent.stroke(StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 1.4), points: pts)
            elements.append(Element(id: "e\(k)", pageId: "p", zKey: "a0", content: c, bounds: try c.bounds(), createdAt: 0, updatedAt: 0))
        }
        let lasso = (0..<200).map { i -> Point in
            let t = Double(i) / 200 * 2 * Double.pi
            return Point(150 + 140 * cos(t), 250 + 220 * sin(t))
        }
        var selected: [String] = []
        let lassoMs = median(5) { selected = (try? Lasso.select(polygon: lasso, elements: elements)) ?? [] }
        let swipe = (0..<60).map { Point(Double($0) * 8, 400 + 30 * sin(Double($0) / 5)) }
        var erased = 0
        let eraseMs = median(5) { erased = (try? Eraser.erase(path: swipe, radius: 8, mode: .precise, elements: elements))?.removedIds.count ?? 0 }
        let chosen = elements.filter { selected.contains($0.id) }
        let transformMs = median(5) { _ = try? Lasso.transform(chosen, by: Lasso.gestureTransform(pivot: Point(150, 250), sx: 1.2, sy: 1.2, degrees: 10)) }
        print(String(format: "[perf] lasso over 2000 strokes (%@): %.1f ms, %d selected; precise erase swipe: %.1f ms, %d split; transform selection: %.1f ms",
                     Self.build, lassoMs, selected.count, eraseMs, erased, transformMs))
        XCTAssertGreaterThan(selected.count, 100)
        XCTAssertGreaterThan(erased, 10)
        XCTAssertLessThan(lassoMs, 1000)
        XCTAssertLessThan(eraseMs, 1000)
        XCTAssertLessThan(transformMs, 2000)
    }
}
