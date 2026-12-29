import XCTest
import LecturasCore

/// The «Estante» layout (docs/SPEC.md «Library UI» Estante). The exact numbers are pinned by
/// `conformance/pure/shelf.json`; these tests state the rules a shelf must keep whatever the numbers.
final class ShelfLayoutTests: XCTestCase {
    private func books(_ n: Int) -> [ShelfLayout.Book] {
        (0..<n).map { i in
            ShelfLayout.Book(id: "b\(i)", title: "Libro número \(i * 7919 % 101)", pageCount: 60 + (i * 137) % 1300,
                             coverColor: CoverPalette.entries[i % 10].background)
        }
    }

    func testThicknessFollowsThePageCount() {
        func t(_ pages: Int) -> Double { ShelfLayout.spine(title: "Rayuela", pageCount: pages, coverColor: "#2F5D50").thickness }
        XCTAssertEqual(t(0), 22)
        XCTAssertEqual(t(-10), 22)
        XCTAssertEqual(t(133), 22)
        XCTAssertEqual(t(412), 35)
        XCTAssertEqual(t(978), 60)
        XCTAssertEqual(t(50_000), 60)
        XCTAssertLessThan(t(200), t(600))
    }

    func testTheSameTitleAlwaysGivesTheSameSpine() {
        let a = ShelfLayout.spine(title: "El  TÚNEL ", pageCount: 158, coverColor: "#3a3a3c")
        let b = ShelfLayout.spine(title: "el tunel", pageCount: 158, coverColor: "#3A3A3C")
        XCTAssertEqual(a, b)
        XCTAssertTrue([160.0, 172, 184].contains(a.height))
        XCTAssertTrue((0...2).contains(a.band))
    }

    func testInkContrastsWithTheCover() {
        for e in CoverPalette.entries {
            XCTAssertEqual(ShelfLayout.ink(on: e.background), e.ink, e.id)
        }
        XCTAssertEqual(ShelfLayout.ink(on: "#FFFFFF"), "#2A2418")
        XCTAssertEqual(ShelfLayout.ink(on: "#000000"), "#FFFFFF")
    }

    func testColorsThatAreNotColorsFallBack() {
        for bad in ["", "#fff", "nope", "#12345G", "#+1234F", "#2F5D50FF"] {
            XCTAssertEqual(ShelfLayout.background(bad), "#7A6C5D", bad)
        }
        XCTAssertEqual(ShelfLayout.background("d9b44a"), "#D9B44A")
    }

    func testEveryBookIsPlacedOnceAndNothingOverlaps() {
        for width in [1400.0, 1138, 820, 600, 599, 380, 320] {
            for featured in [false, true] {
                for n in [0, 1, 2, 3, 4, 9, 10, 40, 150] {
                    let input = books(n)
                    let metrics = ShelfLayout.Metrics.forWidth(width)
                    let rows = ShelfLayout.rows(input, width: width, metrics: metrics, featured: featured)
                    XCTAssertEqual(rows.flatMap(\.items).map(\.bookId).sorted(), input.map(\.id).sorted(), "\(width) \(n)")
                    for row in rows {
                        XCTAssertFalse(row.items.isEmpty)
                        let upright = row.items.filter { $0.placement == .standing || $0.placement == .leaning }
                        let pile = row.items.filter { $0.placement == .stacked }
                        let faces = row.items.filter { $0.placement == .faceOut }
                        var spans = upright.map { ($0.x, $0.x + $0.width) }
                        if let lo = pile.map(\.x).min(), let hi = pile.map({ $0.x + $0.width }).max() { spans.append((lo, hi)) }
                        spans += faces.map { ($0.x, $0.x + $0.width) }
                        for (a, b) in zip(spans, spans.dropFirst()) { XCTAssertLessThanOrEqual(a.1, b.0, "\(width) \(n)") }
                        XCTAssertGreaterThanOrEqual(spans.first?.0 ?? 0, metrics.padding)
                        XCTAssertLessThanOrEqual(spans.last?.1 ?? 0, width - metrics.padding, "\(width) \(n)")
                        XCTAssertLessThanOrEqual(upright.filter { $0.placement == .leaning }.count, 1)
                        XCTAssertEqual(upright.last?.placement == .leaning, upright.count >= 4)
                        XCTAssertTrue(pile.isEmpty || pile.count == 3)
                        XCTAssertLessThanOrEqual(row.items.map { $0.y + $0.height }.max() ?? 0, metrics.rowHeight)
                    }
                }
            }
        }
    }

    func testTheFirstBooksAreShownFaceOut() {
        let input = books(30)
        let rows = ShelfLayout.rows(input, width: 1138, metrics: .regular)
        XCTAssertEqual(rows[0].items.filter { $0.placement == .faceOut }.map(\.bookId), ["b0", "b1", "b2"])
        let featured = ShelfLayout.rows(input, width: 1138, metrics: .regular, featured: true)
        XCTAssertEqual(featured[0].items.filter { $0.placement == .faceOut }.map(\.bookId), ["b0", "b1", "b2", "b3"])
    }

    func testARowTooNarrowForAnythingStillHoldsOneBook() {
        let rows = ShelfLayout.rows(books(5), width: 0, metrics: .compact)
        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(rows.allSatisfy { $0.items.count == 1 && $0.items[0].placement == .standing })
    }
}
