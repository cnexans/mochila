import CoreGraphics
import LecturasCore
@_spi(Lecturas) import LibretaCore
import XCTest

/// Replays a recorded-format Pencil sequence (Fixtures/pencil-palm.json: a stroke over the first text line of page 1
/// shown at 1.5×, a resting palm landing mid-stroke, a stray finger inside the palm grace, a later finger tap)
/// through the surface's router and wet stroke, then commits what the page would (CA4/CA5, D28): the highlight is
/// created, the page does not turn, nothing zooms; the stored ink keeps the Pencil's pressure and tilt.
@MainActor
final class PencilReplayTests: XCTestCase {
    struct Recording: Decodable {
        struct Event: Decodable {
            var phase: String
            var id: Int
            var kind: TouchKind
            var radius: Double
            var samples: [PencilSample]
        }
        var scale: Double
        var events: [Event]
    }

    private func recording() throws -> Recording {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "pencil-palm", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Recording.self, from: Data(contentsOf: url))
    }

    /// Feeds the recording to a router with `policy`; returns every event.
    private func replay(_ rec: Recording, policy: SurfacePolicy) -> [SurfaceEvent] {
        var router = TouchRouter(policy: policy)
        var out: [SurfaceEvent] = []
        for e in rec.events {
            let last = e.samples.last!
            let c = Contact(id: e.id, kind: e.kind, location: CGPoint(x: last.x, y: last.y), time: last.timestamp,
                            majorRadius: e.radius, samples: e.samples)
            switch e.phase {
            case "began": out += router.began(c)
            case "moved": out += router.moved(c)
            case "ended": out += router.ended(c)
            default: out += router.cancelled(c)
            }
        }
        return out
    }

    func test_D28_pencilWithPalmHighlightsWithoutTurningOrZooming() throws {
        let rec = try recording()
        let t = try TestApp()
        let book = try t.addPDF("palma.pdf", title: "Palma", author: "Ana", pages: 6)
        let reader = try t.open(book)
        reader.tool = .highlight
        let events = replay(rec, policy: SurfacePolicy(handTool: false))
        let ended = events.compactMap { e -> SurfaceDrag? in if case .ended(let d) = e { return d }; return nil }
        XCTAssertEqual(ended.count, 2, "the Pencil stroke and the later finger tap; the palm and the stray finger: nothing")
        XCTAssertFalse(events.contains(.cancelled), "the palm never cancels the stroke")
        let stroke = try XCTUnwrap(ended.first)
        XCTAssertEqual(stroke.role, .tool)
        XCTAssertEqual(stroke.kind, .pencil)
        XCTAssertEqual(ended.last?.role, .navigate)
        XCTAssertEqual(ended.last?.tapCount, 1)

        // What the page view does with the stroke under «Resaltar texto»: select from the start to the end point.
        let s = rec.scale
        let text = try XCTUnwrap(reader.positionedText(1))
        let range = try XCTUnwrap(TextSelection.range(in: text, from: (Double(stroke.start.x) / s, Double(stroke.start.y) / s),
                                                      to: (Double(stroke.location.x) / s, Double(stroke.location.y) / s)))
        reader.addHighlight(page: 1, range: range)
        XCTAssertEqual(reader.highlights.count, 1)
        XCTAssertEqual(reader.highlights.first?.text.hasPrefix("Pagina"), true, reader.highlights.first?.text ?? "")
        XCTAssertEqual(reader.page, 1, "no page turn")
        XCTAssertEqual(reader.zoom, 1, "no zoom")
    }

    func test_strokeKeepsPressureAndTiltAndMatchesTheWetStroke() throws {
        let rec = try recording()
        let events = replay(rec, policy: SurfacePolicy(handTool: false))
        guard case .ended(let d)? = events.first(where: { if case .ended = $0 { return true }; return false }) else {
            return XCTFail("no stroke")
        }
        let style = try Annotations.markerStyle(color: .green, width: 18)
        let wet = WetInkSpec(style: style, scale: CGFloat(rec.scale))
        let points = TouchSurfaceView.inkPoints(d, wet: wet)
        XCTAssertGreaterThan(points.count, 20)
        XCTAssertEqual(points.first!.x, 55, accuracy: 0.5)
        XCTAssertEqual(points.first!.y, 58, accuracy: 0.5)
        XCTAssertEqual(points.last!.x, 200, accuracy: 1)
        XCTAssertNotNil(points[points.count / 2].pressure)
        XCTAssertGreaterThan(points[points.count / 2].pressure ?? 0, points.first!.pressure ?? 1, "pressure rises mid-stroke")
        XCTAssertEqual(points[3].tilt, 32, accuracy: 0.5)
        XCTAssertEqual(points[3].azimuth, 35, accuracy: 0.5)
        XCTAssertTrue(zip(points, points.dropFirst()).allSatisfy { $0.time <= $1.time })

        // The wet stroke shows the same points once every sample arrived (what is stored is what was drawn, plus
        // the catch-up to the last raw sample).
        var w = WetStroke(tool: .highlighter, start: d.startTime, scale: rec.scale)
        w.add(d.samples)
        XCTAssertLessThanOrEqual(points.count - w.displayPoints.count, 1, "at most the catch-up sample of the pen-up")
        XCTAssertEqual(w.displayPoints.first, points.first)

        // Stored as a marker stroke on the page and as ink on a sheet, through the app models.
        let t = try TestApp()
        let book = try t.addPDF("tinta.pdf", title: "Tinta", author: "Ana", pages: 3)
        let reader = try t.open(book)
        reader.addMarker(page: 1, points: points)
        XCTAssertEqual(reader.markers.count, 1)
        reader.notes.show()
        reader.notes.tool = .pencil
        let sheetPoints = TouchSurfaceView.inkPoints(d, wet: WetInkSpec(style: try XCTUnwrap(reader.notes.strokeStyle), scale: 1))
        reader.notes.addStroke(sheetPoints)
        XCTAssertEqual(reader.notes.elements.count, 1)
        XCTAssertEqual(reader.notes.referenceLabel, "p. 1")
    }

    func test_predictedSamplesAreShownButNeverStored() {
        var w = WetStroke(tool: .ballpoint, start: 0, scale: 1)
        let real = (0..<10).map { PencilSample(x: Double($0 * 10), y: 0, timestamp: Double($0) / 120, kind: .pencil, force: 1, maximumPossibleForce: 4) }
        let predicted = [PencilSample(x: 140, y: 0, timestamp: 0.12, kind: .pencil, force: 1, maximumPossibleForce: 4, predicted: true)]
        w.add(real, predicted: predicted)
        XCTAssertGreaterThan(w.displayPoints.count, 10)
        XCTAssertGreaterThan(w.displayPoints.last!.x, 100)
        let stored = w.finish()
        XCTAssertEqual(stored.count, 10 + (stored.count > 10 ? 1 : 0))
        XCTAssertLessThanOrEqual(stored.last!.x, 90.01)
    }

    func test_fingerSamplesHaveNoPressure() {
        let p = PencilMapping.strokePoint(PencilSample(x: 30, y: 60, timestamp: 1, kind: .finger), start: 1, scale: 2)
        XCTAssertNil(p.pressure)
        XCTAssertEqual(p.x, 15)
        XCTAssertEqual(p.y, 30)
    }
}
