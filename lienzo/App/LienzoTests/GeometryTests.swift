import LienzoCore
import XCTest

final class ViewportTests: XCTestCase {
    func testRoundTrip() {
        let v = Viewport(offset: CGPoint(x: 30, y: -20), scale: 1.5)
        let p = CGPoint(x: 123, y: 456)
        let back = v.toWorld(v.toScreen(p))
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
        XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
    }

    func testZoomKeepsAnchorFixed() {
        var v = Viewport(offset: CGPoint(x: 10, y: 10), scale: 1)
        let anchor = CGPoint(x: 400, y: 300)
        let world = v.toWorld(anchor)
        v.zoom(by: 2.5, around: anchor)
        XCTAssertEqual(v.scale, 2.5)
        let screen = v.toScreen(world)
        XCTAssertEqual(screen.x, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(screen.y, anchor.y, accuracy: 1e-9)
        v.zoom(by: 100, around: anchor)
        XCTAssertEqual(v.scale, Viewport.maxScale)
        v.zoom(by: 0.0001, around: anchor)
        XCTAssertEqual(v.scale, Viewport.minScale)
    }

    func testFittingCentersContent() {
        let content = CGRect(x: 1000, y: 1000, width: 400, height: 200)
        let v = Viewport.fitting(content, in: CGSize(width: 1200, height: 800))
        XCTAssertEqual(v.scale, 1)
        let center = v.toScreen(CGPoint(x: content.midX, y: content.midY))
        XCTAssertEqual(center.x, 600, accuracy: 1e-9)
        XCTAssertEqual(center.y, 400, accuracy: 1e-9)
    }
}

final class ConnectionGeometryTests: XCTestCase {
    func testSegmentStartsAndEndsAtBorders() throws {
        let a = CGRect(x: 0, y: 0, width: 100, height: 50)
        let b = CGRect(x: 300, y: 0, width: 100, height: 50)
        let s = try XCTUnwrap(ConnectionGeometry.segment(from: a, to: b, gap: 0))
        XCTAssertEqual(s.start.x, 100, accuracy: 1e-9)
        XCTAssertEqual(s.end.x, 300, accuracy: 1e-9)
        XCTAssertEqual(s.start.y, 25, accuracy: 1e-9)
        XCTAssertNil(ConnectionGeometry.segment(from: a, to: a.offsetBy(dx: 10, dy: 0)))
    }

    func testDistanceToSegment() {
        let d = ConnectionGeometry.distance(from: CGPoint(x: 50, y: 10), toSegment: .zero, CGPoint(x: 100, y: 0))
        XCTAssertEqual(d, 10, accuracy: 1e-9)
        let end = ConnectionGeometry.distance(from: CGPoint(x: 103, y: 4), toSegment: .zero, CGPoint(x: 100, y: 0))
        XCTAssertEqual(end, 5, accuracy: 1e-9)
    }
}

final class CanvasLayoutTests: XCTestCase {
    private func item(_ id: String, _ kind: ItemKind, x: Double, y: Double, w: Double? = nil, h: Double? = nil,
                      parent: String? = nil, sort: Double = 0, text: String? = nil) -> Item {
        Item(id: id, boardId: "b", kind: kind, x: x, y: y, w: w, h: h, parentItemId: parent, sortIndex: sort,
             content: ItemContent(text: text, title: kind == .column ? "Col" : nil))
    }

    func testColumnStacksChildrenLikeCore() throws {
        let column = item("col", .column, x: 100, y: 50)
        let a = item("a", .note, x: 0, y: 0, parent: "col", sort: 1, text: "uno")
        let b = item("b", .note, x: 0, y: 0, parent: "col", sort: 0, text: "dos\ntres")
        let layout = CanvasLayout(items: [column, a, b], measured: [:])
        XCTAssertEqual(layout.childrenOf["col"], ["b", "a"])
        XCTAssertEqual(layout.drawOrder, ["col", "b", "a"])
        let fb = try XCTUnwrap(layout.frame(of: "b"))
        let fa = try XCTUnwrap(layout.frame(of: "a"))
        XCTAssertEqual(fb.minX, 112)
        XCTAssertEqual(fb.minY, 94)
        XCTAssertEqual(fb.width, 236)
        XCTAssertEqual(fa.minY, fb.maxY + 8, accuracy: 1e-9)
        // Same height formula as LienzoCore.Geometry.columnHeight (with the same child heights).
        let columnFrame = try XCTUnwrap(layout.frame(of: "col"))
        XCTAssertEqual(columnFrame.height, 44 + fb.height + 8 + fa.height + 8 + 12, accuracy: 1e-9)
    }

    func testMeasuredHeightsWin() throws {
        let note = item("n", .note, x: 0, y: 0, text: "x")
        let layout = CanvasLayout(items: [note], measured: ["n": 333])
        XCTAssertEqual(try XCTUnwrap(layout.frame(of: "n")).height, 333)
    }

    func testCullingAndHitTesting() {
        var items: [Item] = []
        for i in 0..<500 {
            items.append(item("n\(i)", .note, x: Double(i % 25) * 300, y: Double(i / 25) * 200, text: "nota \(i)"))
        }
        let layout = CanvasLayout(items: items, measured: [:])
        let visible = layout.visibleIds(in: CGRect(x: 0, y: 0, width: 1200, height: 800))
        XCTAssertGreaterThan(visible.count, 10)
        XCTAssertLessThan(visible.count, 40)
        XCTAssertEqual(layout.topmostItem(at: CGPoint(x: 310, y: 10)), "n1")
        XCTAssertNil(layout.topmostItem(at: CGPoint(x: 250, y: 10)))
    }

    func testInsertionIndex() {
        let column = item("col", .column, x: 0, y: 0)
        let a = item("a", .note, x: 0, y: 0, parent: "col", sort: 0, text: "a")
        let b = item("b", .note, x: 0, y: 0, parent: "col", sort: 1, text: "b")
        let layout = CanvasLayout(items: [column, a, b], measured: ["a": 50, "b": 50])
        XCTAssertEqual(layout.insertionIndex(inColumn: "col", atY: 0, excluding: []), 0)
        XCTAssertEqual(layout.insertionIndex(inColumn: "col", atY: 44 + 30, excluding: []), 1)
        XCTAssertEqual(layout.insertionIndex(inColumn: "col", atY: 500, excluding: []), 2)
        XCTAssertEqual(layout.insertionIndex(inColumn: "col", atY: 500, excluding: ["a"]), 1)
    }

    func testLayoutPerformance500Cards() {
        var items: [Item] = []
        for i in 0..<500 {
            items.append(item("n\(i)", .note, x: Double(i % 25) * 300, y: Double(i / 25) * 200, text: "nota \(i)\nlínea"))
        }
        measure {
            let layout = CanvasLayout(items: items, measured: [:])
            _ = layout.visibleIds(in: CGRect(x: 0, y: 0, width: 3000, height: 2000))
        }
    }
}

final class NavigationModelTests: XCTestCase {
    func testHistory() {
        let nav = NavigationModel()
        nav.replace(with: "a")
        XCTAssertTrue(nav.push("b"))
        XCTAssertFalse(nav.push("b"))
        nav.push("c")
        XCTAssertEqual(nav.goBack(), "b")
        XCTAssertEqual(nav.goBack(), "a")
        XCTAssertNil(nav.goBack())
        XCTAssertEqual(nav.goForward(), "b")
        nav.push("d")
        XCTAssertFalse(nav.canGoForward)
        nav.prune(keeping: ["d", "b"])
        XCTAssertEqual(nav.backStack, ["b"])
    }

    func testUndoStack() {
        var stack = UserUndoStack()
        stack.record(batchId: "1", title: "A")
        stack.record(batchId: "2", title: "B")
        let entry = stack.popUndo()
        XCTAssertEqual(entry?.batchId, "2")
        stack.pushRedo(.init(batchId: "u2", title: "B"))
        XCTAssertTrue(stack.canRedo)
        stack.record(batchId: "3", title: "C")
        XCTAssertFalse(stack.canRedo)
        stack.remove(batchId: "1")
        XCTAssertEqual(stack.undoEntries.map(\.batchId), ["3"])
    }
}
