import XCTest
@testable import LienzoCore

final class PlanTests: LienzoTestCase {
    func testApplyWithRefs() throws {
        let b = try makeBoard("Plan")
        let json = """
        {"intent": "brainstorm", "ops": [
          {"op": "add", "kind": "column", "title": "Ideas", "ref": "col", "x": 0, "y": 0},
          {"op": "add", "text": "Root idea", "ref": "root", "color": "yellow", "at": [600, 0]},
          {"op": "add", "text": "Child", "$ref": "child", "near": "$root", "dir": "right"},
          {"op": "add", "text": "In column", "in": "$col", "as": "c1"},
          {"op": "add", "kind": "link", "url": "https://youtu.be/dQw4w9WgXcQ", "ref": "vid"},
          {"op": "connect", "from": "$root", "to": "$child", "label": "leads to", "ref": "conn"},
          {"op": "board_new", "title": "Deep dive", "ref": "sub"},
          {"op": "add", "text": "inside sub", "board": "$sub", "ref": "inner"},
          {"op": "link", "to": "$inner", "ref": "pointer"},
          {"op": "edit", "id": "$child", "text": "Child (edited)", "color": "green"},
          {"op": "move", "ids": ["$vid"], "to": [2000, 2000]},
          {"op": "add", "text": "temp", "ref": "tmp"},
          {"op": "rm", "ids": ["$tmp"]},
          {"op": "disconnect", "id": "$conn"},
          {"op": "connect", "from": "Root idea", "to": "$child"}
        ]}
        """
        let plan = try Plan.parse(Data(json.utf8))
        XCTAssertEqual(plan.intent, "brainstorm")
        let result = try store.apply(plan, board: "Plan", actor: agent)
        XCTAssertNotNil(result.batch)
        XCTAssertEqual(result.status, .applied)
        XCTAssertEqual(Set(result.refs.keys), ["col", "root", "child", "c1", "vid", "conn", "sub", "sub.card", "inner", "pointer", "tmp"])
        XCTAssertEqual(try store.batch(result.batch!)?.intent, "brainstorm")
        XCTAssertEqual(try store.batches(actor: agent).count, 1, "one batch for the whole plan")
        let child = try store.requireItem(result.refs["child"]!)
        let root = try store.requireItem(result.refs["root"]!)
        XCTAssertEqual(child.content.text, "Child (edited)")
        XCTAssertEqual(child.color, .green)
        XCTAssertEqual(child.x, root.x + root.w + Geometry.nearGap)
        XCTAssertEqual(try store.item(result.refs["c1"]!)?.parentItemId, result.refs["col"])
        XCTAssertEqual(try store.item(result.refs["vid"]!)?.kind, .video)
        XCTAssertEqual(try store.item(result.refs["vid"]!)?.x, 2000)
        XCTAssertNil(try store.item(result.refs["tmp"]!))
        XCTAssertNil(try store.connection(result.refs["conn"]!))
        XCTAssertEqual(try store.connections(in: b.id).count, 1)
        XCTAssertEqual(try store.board(result.refs["sub"]!)?.parentId, b.id)
        let pointer = try store.requireItem(result.refs["pointer"]!)
        XCTAssertEqual(pointer.kind, .ref)
        XCTAssertEqual(pointer.content.linkedItemId, result.refs["inner"])
        XCTAssertTrue(result.created.contains { $0.ref == "sub" && $0.entity == .board })
        // The whole plan undoes in one step.
        try store.write(actor: user) { try $0.undoBatch(result.batch!) }
        XCTAssertEqual(try store.items(in: b.id).count, 0)
        XCTAssertNil(try store.board(result.refs["sub"]!))
    }

    func testFailureRollsBackEverything() throws {
        let b = try makeBoard("Plan")
        let before = try store.latestSeq()
        let plan = Plan(ops: [
            .object(["op": .string("add"), "text": .string("one"), "ref": .string("a")]),
            .object(["op": .string("add"), "text": .string("two")]),
            .object(["op": .string("connect"), "from": .string("$a"), "to": .string("$missing")]),
        ])
        do {
            _ = try store.apply(plan, board: b.id, actor: agent)
            XCTFail("expected failure")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .invalid)
            XCTAssertTrue(e.message.contains("op #2"), e.message)
        }
        XCTAssertEqual(try store.items(in: b.id).count, 0)
        XCTAssertEqual(try store.latestSeq(), before)
        XCTAssertEqual(try store.batches(actor: agent).count, 0)
    }

    func testPlanValidation() throws {
        let b = try makeBoard("P")
        assertLienzoError(.invalid) { _ = try Plan.parse(Data("{\"nope\": 1}".utf8)) }
        assertLienzoError(.invalid) { _ = try Plan.parse(Data("not json".utf8)) }
        assertLienzoError(.invalid) { _ = try self.store.apply(Plan(ops: [.object(["op": .string("explode")])]), board: b.id, actor: self.agent) }
        assertLienzoError(.invalid) { _ = try self.store.apply(Plan(ops: [.object(["op": .string("add"), "kind": .string("blob")])]), board: b.id, actor: self.agent) }
        assertLienzoError(.invalid) { _ = try self.store.apply(Plan(ops: [.object(["op": .string("add"), "color": .string("pink")])]), board: b.id, actor: self.agent) }
        assertLienzoError(.notFound) { _ = try self.store.apply(Plan(ops: [.object(["op": .string("edit"), "id": .string("Nothing here"), "text": .string("x")])]), board: b.id, actor: self.agent) }
        // Array form works too.
        let arr = try Plan.parse(Data("[{\"op\":\"add\",\"text\":\"hi\"}]".utf8))
        let r = try store.apply(arr, board: b.id, actor: agent, intent: "cli intent")
        XCTAssertEqual(r.created.count, 1)
        XCTAssertEqual(try store.batch(r.batch!)?.intent, "cli intent")
    }

    func testFetchingLinkMetadataIsSkippableAndKeepsPlan() async throws {
        let plan = Plan(ops: [.object(["op": .string("add"), "kind": .string("link"), "url": .string("https://example.com")])])
        let same = await plan.fetchingLinkMetadata(using: LinkMetadataFetcher(isEnabled: false))
        XCTAssertEqual(same.ops, plan.ops)
        let b = try makeBoard("L")
        let r = try store.apply(Plan(ops: [.object(["op": .string("add"), "kind": .string("link"), "url": .string("https://example.com"),
                                                   "title": .string("T"), "imageURL": .string("https://example.com/i.png"),
                                                   "siteName": .string("Ex")])]), board: b.id, actor: agent)
        let link = try store.requireItem(r.created[0].id)
        XCTAssertEqual(link.content.imageURL, "https://example.com/i.png")
        XCTAssertEqual(link.content.siteName, "Ex")
    }

    func testLayoutOpAndBoardNewAtRoot() throws {
        let b = try makeBoard("P")
        let r = try store.apply(Plan(ops: [
            .object(["op": .string("add"), "text": .string("a"), "ref": .string("a"), "x": .number(0), "y": .number(0)]),
            .object(["op": .string("add"), "text": .string("b"), "ref": .string("b"), "x": .number(0), "y": .number(0)]),
            .object(["op": .string("connect"), "from": .string("$a"), "to": .string("$b")]),
            .object(["op": .string("layout"), "mode": .string("tree")]),
            .object(["op": .string("board_new"), "title": .string("Top"), "parent": .string("/"), "ref": .string("top")]),
        ]), board: b.id, actor: agent)
        let a = try store.requireItem(r.refs["a"]!), bb = try store.requireItem(r.refs["b"]!)
        XCTAssertLessThan(a.x, bb.x)
        XCTAssertNil(try store.board(r.refs["top"]!)?.parentId)
        XCTAssertNil(r.refs["top.card"])
    }
}
