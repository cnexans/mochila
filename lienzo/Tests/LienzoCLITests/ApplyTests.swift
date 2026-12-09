import Foundation
import LienzoCore
import XCTest

/// `lienzo apply`: one transaction, one batch, `$ref` resolution, rollback.
final class ApplyTests: CLITestCase {
    func plan(_ json: String) throws -> URL {
        try writeText("plan-\(UUID().uuidString).json", json)
    }

    func test_CA5_applyPlanWithRefs_buildsConnectedMapInOneBatch() throws {
        makeBoard("Mapa")
        let file = try plan("""
        {"intent": "mapa de lanzamiento", "ops": [
          {"op": "add", "text": "Tema central", "ref": "root", "color": "yellow"},
          {"op": "add", "text": "Subtema A", "ref": "a", "near": "$root", "dir": "right"},
          {"op": "add", "text": "Subtema B", "ref": "b", "near": "$a", "dir": "below"},
          {"op": "connect", "from": "$root", "to": "$a", "label": "incluye"},
          {"op": "connect", "from": "$root", "to": "$b", "label": "incluye", "ref": "rb"},
          {"op": "board_new", "title": "Detalle", "ref": "det"},
          {"op": "add", "text": "Dentro del detalle", "board": "$det", "ref": "inner"},
          {"op": "link", "to": "$inner", "near": "$b", "dir": "below", "ref": "lnk"},
          {"op": "edit", "id": "$a", "color": "green"},
          {"op": "layout", "mode": "tree", "items": ["$root", "$a", "$b"]}
        ]}
        """)
        let j = ok("apply", "Mapa", "-f", file.path)
        let batch = try XCTUnwrap(j["batch"]?.stringValue)
        XCTAssertEqual(j["status"]?.stringValue, "applied")
        XCTAssertEqual(j["dryRun"]?.boolValue, false)
        let refs = try XCTUnwrap(j["refs"]?.objectValue)
        XCTAssertEqual(Set(refs.keys), ["root", "a", "b", "rb", "det", "det.card", "inner", "lnk"])
        XCTAssertEqual(j["created"]?.array.count, 8)

        // Everything is in one batch with the plan's intent.
        let acts = ok("activity", "--limit", "1")
        XCTAssertEqual(acts.array.first?["batch"]?["id"]?.stringValue, batch)
        XCTAssertEqual(acts.array.first?["batch"]?["intent"]?.stringValue, "mapa de lanzamiento")
        XCTAssertEqual(ok("batches").array.filter { $0["id"]?.stringValue == batch }.first?["changes"]?.int, j["changes"]?.int)

        // The map is connected and refs resolved to the right cards.
        let show = ok("show", "Mapa")
        let conns = show["connections"]?.array ?? []
        XCTAssertEqual(conns.count, 2)
        XCTAssertEqual(Set(conns.compactMap { $0["fromId"]?.stringValue }), [refs["root"]!.stringValue!])
        XCTAssertEqual(Set(conns.compactMap { $0["toId"]?.stringValue }), [refs["a"]!.stringValue!, refs["b"]!.stringValue!])
        let a = show["items"]?.array.first { $0["id"]?.stringValue == refs["a"]?.stringValue }
        XCTAssertEqual(a?["color"]?.stringValue, "green")
        let ref = show["items"]?.array.first { $0["id"]?.stringValue == refs["lnk"]?.stringValue }
        XCTAssertEqual(ref?["content"]?["linkedItemId"]?.stringValue, refs["inner"]?.stringValue)
        XCTAssertEqual(items("/Mapa/Detalle").first?["title"]?.stringValue, "Dentro del detalle")
    }

    func test_apply_failureRollsBackEverything() throws {
        makeBoard("R")
        makeNote("R", "Existing")
        let before = ok("activity").array.count
        let file = try plan("""
        [{"op": "add", "text": "one", "ref": "one"},
         {"op": "add", "text": "two", "ref": "two"},
         {"op": "board_new", "title": "Should vanish"},
         {"op": "connect", "from": "$one", "to": "$missing"}]
        """)
        let e = fails(["apply", "R", "-f", file.path], code: "invalid", exit: 2)
        XCTAssertTrue(e["message"]?.stringValue?.hasPrefix("op #3 (connect)") == true, e.description)
        XCTAssertEqual(items("R").count, 1, "nothing written")
        XCTAssertEqual(ok("boards").array.count, 1, "board_new rolled back")
        XCTAssertEqual(ok("activity").array.count, before, "no batch recorded")

        let notFound = try plan(#"[{"op":"add","text":"x"},{"op":"rm","id":"R#No such card"}]"#)
        fails(["apply", "R", "-f", notFound.path], code: "not_found", exit: 3)
        XCTAssertEqual(items("R").count, 1)

        fails(["apply", "R", "-f", try plan("{not json").path], code: "invalid", exit: 2)
        fails(["apply", "R", "-f", try plan(#"[{"op":"explode"}]"#).path], code: "invalid", exit: 2)
        fails(["apply", "-f", try plan(#"[{"op":"add","text":"x"}]"#).path], code: "invalid", exit: 2) // no board
    }

    func test_apply_dryRun_validatesWithoutWriting() throws {
        makeBoard("D")
        let file = try plan(#"[{"op":"add","text":"a","ref":"a"},{"op":"add","text":"b","ref":"b"},{"op":"connect","from":"$a","to":"$b"}]"#)
        let j = ok("apply", "D", "-f", file.path, "--dry-run")
        XCTAssertEqual(j["dryRun"]?.boolValue, true)
        XCTAssertEqual(j["batch"], .null)
        XCTAssertEqual(j["changes"]?.int, 3)
        XCTAssertEqual(j["created"]?.array.count, 3)
        XCTAssertEqual(items("D").count, 0)
        XCTAssertEqual(ok("activity").array.count, 1) // only the board creation
    }

    func test_apply_readsPlanFromStdin_andBoardFromPlan() {
        makeBoard("S")
        let j = okArgs(["apply", "-f", "-"], stdin: Data(#"{"board":"S","ops":[{"op":"add","text":"piped"}]}"#.utf8))
        XCTAssertNotNil(j["batch"]?.stringValue)
        XCTAssertEqual(items("S").first?["title"]?.stringValue, "piped")
    }

    func test_apply_intentFlagOverridesPlanIntent() throws {
        makeBoard("I")
        let file = try plan(#"{"intent":"from plan","ops":[{"op":"add","text":"x"}]}"#)
        ok("apply", "I", "-f", file.path, "--intent", "from flag")
        XCTAssertEqual(ok("activity", "--limit", "1").array.first?["batch"]?["intent"]?.stringValue, "from flag")
    }

    func test_skillExamplePlans_applyCleanly() throws {
        let dir = LienzoBinary.packageRoot.appendingPathComponent("skill/lienzo/examples")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        XCTAssertEqual(files.count, 3)
        for f in files {
            let board = f.deletingPathExtension().lastPathComponent
            makeBoard(board)
            let j = ok("apply", board, "-f", f.path, "--no-fetch")
            XCTAssertGreaterThan(j["changes"]?.int ?? 0, 5, f.lastPathComponent)
            XCTAssertNotNil(j["batch"]?.stringValue)
        }
    }
}
