import Foundation
import LienzoCore
import XCTest

/// Every command's JSON shape and the error contract.
final class CommandTests: CLITestCase {
    // MARK: Basics & error contract

    func test_version_reportsVersionAndLibrary() {
        let j = ok("version")
        XCTAssertEqual(j["name"]?.stringValue, "lienzo")
        XCTAssertEqual(j["version"]?.stringValue, LienzoVersion.current)
        XCTAssertEqual(j["schema"]?.int, LienzoVersion.schema)
        XCTAssertEqual(j["home"]?.stringValue.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                       home.standardizedFileURL.path)
        let text = run(["version", "--format", "text"])
        XCTAssertTrue(text.stdoutText.hasPrefix("lienzo \(LienzoVersion.current)"))
        let flag = run(["--version"])
        XCTAssertEqual(flag.status, 0)
        XCTAssertTrue(flag.stdoutText.contains(LienzoVersion.current))
    }

    func test_help_exitsZeroAndListsCommands() {
        let r = run(["--help"])
        XCTAssertEqual(r.status, 0)
        for cmd in ["boards", "board", "show", "add", "apply", "import", "export", "watch", "mcp", "neighbors", "backlinks", "path"] {
            XCTAssertTrue(r.stdoutText.contains(cmd), "help lists \(cmd)")
        }
        XCTAssertEqual(run(["add"]).status, 0, "a command group without subcommand prints help")
    }

    func test_usageErrors_exit2_withJSONOnStderr() {
        fails(["frobnicate"], code: "usage", exit: 2)
        fails(["add", "note"], code: "usage", exit: 2)
        fails(["neighbors", "x", "--dir", "sideways"], code: "usage", exit: 2)
        makeBoard("B")
        fails(["move", "B#x"], code: "usage", exit: 2) // no target option
        fails(["add", "note", "B", "x", "--at", "12"], code: "invalid", exit: 2)
        fails(["add", "note", "B", "x", "--color", "magenta"], code: "invalid", exit: 2)
    }

    func test_notFound_exit3_withHint() {
        let e = fails(["show", "/Nope"], code: "not_found", exit: 3)
        XCTAssertNotNil(e["hint"]?.stringValue)
        fails(["cat", "zzzzzzzz"], code: "not_found", exit: 3)
    }

    func test_ambiguousReference_exit4_listsCandidates() {
        makeBoard("Alpha")
        makeBoard("Beta")
        makeBoard("Notes", parent: "/Alpha")
        makeBoard("Notes", parent: "/Beta")
        let e = fails(["show", "Notes"], code: "ambiguous", exit: 4)
        let candidates = e["candidates"]?.array ?? []
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(Set(candidates.compactMap { $0["path"]?.stringValue }), ["/Alpha/Notes", "/Beta/Notes"])
        ok("show", "/Alpha/Notes")
    }

    func test_globalOptions_acceptedBeforeAndAfterSubcommand() {
        let a = run(["--format", "text", "version"])
        XCTAssertEqual(a.status, 0)
        XCTAssertTrue(a.stdoutText.hasPrefix("lienzo "))
        let other = home.deletingLastPathComponent().appendingPathComponent("other-library")
        let j = okArgs(["--home", other.path, "board", "new", "Elsewhere"])
        XCTAssertNotNil(j["board"])
        XCTAssertEqual(okArgs(["boards", "--home", other.path]).array.count, 1)
        XCTAssertEqual(ok("boards").array.count, 0, "--home did not leak into the default library")
    }

    // MARK: Boards

    func test_boardCommands_newRenamePermissionInfoRm() {
        let root = ok("board", "new", "Investigación")
        XCTAssertEqual(root["path"]?.stringValue, "/Investigación")
        XCTAssertNotNil(root["batch"]?.stringValue)
        XCTAssertEqual(root["status"]?.stringValue, "applied")
        XCTAssertNil(root["card"])

        let child = ok("board", "new", "Lanzamiento Q1", "--parent", "/Investigación", "--intent", "plan")
        XCTAssertEqual(child["path"]?.stringValue, "/Investigación/Lanzamiento Q1")
        XCTAssertEqual(child["card"]?["kind"]?.stringValue, "board")
        let childId = child["board"]?["id"]?.stringValue ?? ""

        let list = ok("boards").array
        XCTAssertEqual(list.map { $0["path"]?.stringValue ?? "" }, ["/Investigación", "/Investigación/Lanzamiento Q1"])
        XCTAssertEqual(list[0]["itemCount"]?.int, 1)
        XCTAssertEqual(list[0]["childCount"]?.int, 1)
        XCTAssertEqual(list[1]["depth"]?.int, 1)

        let renamed = ok("board", "rename", childId, "Launch")
        XCTAssertEqual(renamed["path"]?.stringValue, "/Investigación/Launch")
        ok("show", "/investigación/launch") // case-insensitive path

        let perm = ok("board", "permission", "/Investigación/Launch", "confirm")
        XCTAssertEqual(perm["board"]?["permission"]?.stringValue, "confirm")

        let info = ok("board", "info", "/Investigación")
        XCTAssertEqual(info["children"]?.array.count, 1)
        XCTAssertEqual(info["deepLink"]?.stringValue?.hasPrefix("lienzo://b/"), true)

        let rm = ok("board", "rm", "/Investigación", "--actor", "user")
        XCTAssertEqual(Set(rm["deleted"]?["boards"]?.array.compactMap(\.stringValue) ?? []).count, 2)
        XCTAssertEqual(ok("boards").array.count, 0)
    }

    func test_show_markdownAndJSON_withDepth() {
        makeBoard("Top")
        makeBoard("Sub", parent: "/Top")
        let a = makeNote("/Top", "Alpha idea", ["--color", "yellow"])
        let b = makeNote("/Top", "Beta")
        ok("connect", a, b, "--label", "leads to")
        makeNote("/Top/Sub", "Inside sub")

        let md = run(["show", "/Top", "--format", "md"]).stdoutText
        XCTAssertTrue(md.hasPrefix("# Top"))
        XCTAssertTrue(md.contains("**Alpha idea** `\(a)` (yellow)"))
        XCTAssertTrue(md.contains("\"leads to\""))
        XCTAssertFalse(md.contains("Inside sub"))
        let deep = run(["show", "/Top", "--format", "md", "--depth", "1"]).stdoutText
        XCTAssertTrue(deep.contains("Inside sub"))

        let j = ok("show", "/Top", "--depth", "1")
        XCTAssertEqual(j["board"]?["title"]?.stringValue, "Top")
        XCTAssertEqual(j["path"]?.stringValue, "/Top")
        XCTAssertEqual(j["items"]?.array.count, 3) // 2 notes + sub-board card
        XCTAssertEqual(j["connections"]?.array.count, 1)
        let linked = j["linked"]?.array ?? []
        XCTAssertEqual(linked.count, 1)
        XCTAssertEqual(linked.first?["path"]?.stringValue, "/Top/Sub")
        XCTAssertEqual(linked.first?["items"]?.array.first?["content"]?["text"]?.stringValue, "Inside sub")
    }

    // MARK: Cards

    func test_addVariants_noteLinkVideoImageColumnBoard() throws {
        makeBoard("Cards")
        let note = ok("add", "note", "Cards", "# Heading\nbody", "--at", "100,50", "--color", "purple", "--w", "300")
        XCTAssertEqual(note["item"]?["kind"]?.stringValue, "note")
        XCTAssertEqual(note["item"]?["x"]?.doubleValue, 100)
        XCTAssertEqual(note["item"]?["y"]?.doubleValue, 50)
        XCTAssertEqual(note["item"]?["w"]?.doubleValue, 300)
        XCTAssertEqual(note["item"]?["color"]?.stringValue, "purple")
        XCTAssertEqual(note["title"]?.stringValue, "Heading")
        XCTAssertEqual(note["item"]?["updatedBy"]?.stringValue, "agent:cli")
        let noteId = note["item"]?["id"]?.stringValue ?? ""

        let near = ok("add", "note", "Cards", "Right of it", "--near", noteId, "--dir", "right")
        XCTAssertEqual(near["item"]?["x"]?.doubleValue, 100 + 300 + 60)
        XCTAssertEqual(near["item"]?["y"]?.doubleValue, 50)

        let stdinNote = okArgs(["add", "note", "Cards", "-"], stdin: Data("From stdin\nsecond line\n".utf8))
        XCTAssertEqual(stdinNote["item"]?["content"]?["text"]?.stringValue, "From stdin\nsecond line")

        let link = ok("add", "link", "Cards", "example.com/article", "--title", "Example", "--no-fetch")
        XCTAssertEqual(link["item"]?["kind"]?.stringValue, "link")
        XCTAssertEqual(link["item"]?["content"]?["url"]?.stringValue, "https://example.com/article")
        XCTAssertEqual(link["item"]?["content"]?["title"]?.stringValue, "Example")

        let video = ok("add", "link", "Cards", "https://youtu.be/dQw4w9WgXcQ", "--no-fetch")
        XCTAssertEqual(video["item"]?["kind"]?.stringValue, "video")
        XCTAssertEqual(video["item"]?["content"]?["videoId"]?.stringValue, "dQw4w9WgXcQ")

        let png = try writeFile("figure.png", Self.pngData)
        let image = ok("add", "image", "Cards", png.path, "--title", "Figure 1")
        XCTAssertEqual(image["item"]?["kind"]?.stringValue, "image")
        XCTAssertEqual(image["item"]?["content"]?["assetId"]?.stringValue?.count, 64)
        let relative = ok("add", "image", "Cards", "figure.png") // relative to the working directory
        XCTAssertEqual(relative["item"]?["content"]?["assetId"]?.stringValue, image["item"]?["content"]?["assetId"]?.stringValue)
        fails(["add", "image", "Cards", "missing.png"], code: "not_found", exit: 3)

        let column = ok("add", "column", "Cards", "To do")
        let columnId = column["item"]?["id"]?.stringValue ?? ""
        let inColumn = ok("add", "note", "Cards", "Task", "--in", "To do")
        XCTAssertEqual(inColumn["item"]?["parentItemId"]?.stringValue, columnId)

        let sub = ok("add", "board", "Cards", "Child")
        XCTAssertEqual(sub["path"]?.stringValue, "/Cards/Child")
        XCTAssertEqual(sub["card"]?["boardId"]?.stringValue, ok("show", "Cards")["board"]?["id"]?.stringValue)

        let ls = items("Cards")
        XCTAssertEqual(ls.count, 10)
        let task = ls.first { $0["title"]?.stringValue == "Task" }
        XCTAssertEqual(task?["columnTitle"]?.stringValue, "To do")
        let col = ls.first { $0["id"]?.stringValue == columnId }
        XCTAssertEqual(col?["children"]?.array.count, 1)

        // Auto placement never overlaps.
        let frames = ls.filter { $0["columnId"] == nil }.map { ($0["x"]!.doubleValue!, $0["y"]!.doubleValue!, $0["w"]!.doubleValue!) }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] where a.0 == b.0 { XCTAssertNotEqual(a.1, b.1, "two cards at the same position") }
        }
    }

    func test_editMoveConnectDisconnectRm() {
        makeBoard("E")
        let a = makeNote("E", "First", ["--at", "0,0"])
        let b = makeNote("E", "Second", ["--at", "400,0"])
        let c = makeNote("E", "Third", ["--at", "800,0"])

        let edited = ok("edit", a, "--text", "First (edited)", "--color", "green", "--w", "260")
        XCTAssertEqual(edited["item"]?["content"]?["text"]?.stringValue, "First (edited)")
        XCTAssertEqual(edited["item"]?["color"]?.stringValue, "green")
        XCTAssertEqual(edited["item"]?["version"]?.int, 2)
        let cleared = ok("edit", "E#First (edited)", "--color", "default", "--h", "auto")
        XCTAssertNil(cleared["item"]?["color"])
        fails(["edit", a], code: "invalid", exit: 2)
        fails(["edit", a, "--url", "https://x.y"], code: "invalid", exit: 2) // notes have no URL

        let moved = ok("move", b, c, "--by", "10,20")
        XCTAssertEqual(moved["items"]?.array.compactMap { $0["x"]?.doubleValue }, [410, 810])
        let to = ok("move", b, "--to", "0,500")
        XCTAssertEqual(to["items"]?.array.first?["y"]?.doubleValue, 500)
        let near = ok("move", c, "--near", b, "--dir", "below")
        XCTAssertEqual(near["items"]?.array.first?["x"]?.doubleValue, 0)
        XCTAssertGreaterThan(near["items"]?.array.first?["y"]?.doubleValue ?? 0, 500)

        let column = ok("add", "column", "E", "Col")["item"]?["id"]?.stringValue ?? ""
        let into = ok("move", b, c, "--in", column)
        XCTAssertEqual(into["items"]?.array.compactMap { $0["parentItemId"]?.stringValue }, [column, column])
        let out = ok("move", c, "--out")
        XCTAssertNil(out["items"]?.array.first?["parentItemId"])

        let conn = ok("connect", a, "Second", "--label", "then", "--style", "dashed", "--color", "red")
        XCTAssertEqual(conn["connection"]?["fromId"]?.stringValue, a)
        XCTAssertEqual(conn["connection"]?["toId"]?.stringValue, b)
        XCTAssertEqual(conn["connection"]?["style"]?.stringValue, "dashed")
        let connId = conn["connection"]?["id"]?.stringValue ?? ""
        let again = ok("connect", a, b, "--label", "after")
        XCTAssertEqual(again["connection"]?["id"]?.stringValue, connId, "connect is idempotent per pair")
        XCTAssertEqual(again["connection"]?["label"]?.stringValue, "after")

        fails(["disconnect", a], code: "invalid", exit: 2)
        let d1 = ok("disconnect", connId)
        XCTAssertEqual(d1["connections"]?.array.count, 1)
        ok("connect", a, c)
        let d2 = ok("disconnect", a, c)
        XCTAssertEqual(d2["connections"]?.array.count, 1)
        fails(["disconnect", a, c], code: "not_found", exit: 3)

        ok("connect", a, b)
        let rm = ok("rm", a, c)
        XCTAssertEqual(Set(rm["deleted"]?["items"]?.array.compactMap(\.stringValue) ?? []), [a, c])
        XCTAssertEqual(rm["deleted"]?["connections"]?.array.count, 1, "deleting a card deletes its connections")
        fails(["rm", "E"], code: "invalid", exit: 2) // boards go through `board rm`
        XCTAssertEqual(Set(items("E").compactMap { $0["id"]?.stringValue }), [b, column])
    }

    func test_rmBoardCard_keepsChildBoardUnlessWithBoard() {
        makeBoard("P")
        let card1 = ok("add", "board", "P", "Keep")["card"]?["id"]?.stringValue ?? ""
        let card2 = ok("add", "board", "P", "Drop")["card"]?["id"]?.stringValue ?? ""
        ok("rm", card1)
        ok("show", "/P/Keep")
        ok("rm", card2, "--with-board")
        fails(["show", "/P/Drop"], code: "not_found", exit: 3)
    }

    func test_link_createsRefCardToBoardAndCard() {
        makeBoard("Src")
        makeBoard("Dst")
        let target = makeNote("Dst", "Target card")
        let toBoard = ok("link", "Src", "--to", "/Dst")
        XCTAssertEqual(toBoard["item"]?["kind"]?.stringValue, "ref")
        XCTAssertNil(toBoard["item"]?["content"]?["linkedItemId"])
        let toCard = ok("link", "Src", "--to", "/Dst#Target card", "--color", "blue")
        XCTAssertEqual(toCard["item"]?["content"]?["linkedItemId"]?.stringValue, target)
        XCTAssertEqual(toCard["title"]?.stringValue, "Dst › Target card")
        fails(["link", "Src", "--to", "/Nope"], code: "not_found", exit: 3)
    }

    func test_layout_modes() {
        makeBoard("L")
        let a = makeNote("L", "Root", ["--at", "0,0", "--color", "yellow"])
        let b = makeNote("L", "Child 1", ["--at", "0,0"])
        let c = makeNote("L", "Child 2", ["--at", "0,0"])
        ok("connect", a, b)
        ok("connect", a, c)
        let tree = ok("layout", "L", "--mode", "tree")
        XCTAssertEqual(tree["moved"]?.int, 3)
        let pos = Dictionary(uniqueKeysWithValues: items("L").map { ($0["id"]!.stringValue!, ($0["x"]!.doubleValue!, $0["y"]!.doubleValue!)) })
        XCTAssertLessThan(pos[a]!.0, pos[b]!.0, "tree layout goes left to right")
        XCTAssertEqual(pos[b]!.0, pos[c]!.0)
        XCTAssertNotEqual(pos[b]!.1, pos[c]!.1)
        let only = ok("layout", "L", "--mode", "grid", "--items", b, c)
        XCTAssertEqual(only["moved"]?.int, 2)
        ok("layout", "L", "--mode", "cluster")
    }

    func test_search_findsCardsAndBoards() {
        makeBoard("Viajes")
        makeNote("Viajes", "Reserva en Kioto\nhotel cerca de la estación")
        makeNote("Viajes", "Comprar adaptador")
        let hits = ok("search", "kioto")
        XCTAssertEqual(hits.array.count, 1)
        XCTAssertEqual(hits.array.first?["boardPath"]?.stringValue, "/Viajes")
        XCTAssertEqual(ok("search", "estacion").array.count, 1, "accent-insensitive")
        XCTAssertEqual(ok("search", "viaj", "--kind", "board").array.first?["entity"]?.stringValue, "board")
        XCTAssertEqual(ok("search", "zzz").array.count, 0)
    }

    func test_activityAndBatches_recordActorAndIntent() {
        makeBoard("A")
        okArgs(["add", "note", "A", "hello", "--actor", "claude", "--intent", "greeting"])
        let acts = ok("activity", "--limit", "1")
        let first = acts.array.first
        XCTAssertEqual(first?["batch"]?["actor"]?.stringValue, "agent:claude")
        XCTAssertEqual(first?["batch"]?["intent"]?.stringValue, "greeting")
        XCTAssertEqual(first?["counts"]?["item.create"]?.int, 1)
        let change = first?["changes"]?.array.first
        XCTAssertEqual(change?["title"]?.stringValue, "hello")
        XCTAssertEqual(change?["kind"]?.stringValue, "note")
        XCTAssertNil(change?["after"], "compact by default")
        let full = ok("activity", "--limit", "1", "--full")
        XCTAssertNotNil(full.array.first?["changes"]?.array.first?["after"])

        let lastSeq = first?["lastSeq"]?.int ?? 0
        XCTAssertEqual(ok("activity", "--since", "\(lastSeq)").array.count, 0)

        let env = okArgs(["add", "note", "A", "env actor"], env: ["LIENZO_ACTOR": "gemini"])
        XCTAssertEqual(env["item"]?["updatedBy"]?.stringValue, "agent:gemini")

        let batches = ok("batches", "--by", "claude")
        XCTAssertEqual(batches.array.count, 1)
        XCTAssertEqual(batches.array.first?["status"]?.stringValue, "applied")
        XCTAssertEqual(ok("batches", "--board", "A").array.count, 3)
        XCTAssertEqual(ok("batches", "--status", "pending").array.count, 0)
    }

    func test_open_dryRunPrintsDeepLink() {
        let board = makeBoard("O")
        let note = makeNote("O", "Card")
        XCTAssertEqual(ok("open", "O", "--dry-run")["url"]?.stringValue, "lienzo://b/\(board)")
        let j = ok("open", note, "--dry-run")
        XCTAssertEqual(j["url"]?.stringValue, "lienzo://b/\(board)#\(note)")
        XCTAssertEqual(j["opened"]?.boolValue, false)
        // LIENZO_NO_OPEN (set by the test harness) also suppresses launching the app.
        XCTAssertEqual(ok("open", "O")["opened"]?.boolValue, false)
    }

    func test_export_mdAndJSON_toStdoutAndFile() throws {
        makeBoard("X")
        makeNote("X", "Exported note")
        let md = run(["export", "X"])
        XCTAssertEqual(md.status, 0)
        XCTAssertTrue(md.stdoutText.contains("Exported note"))
        let json = run(["export", "X", "--format", "json"]).json()
        XCTAssertEqual(json["format"]?.stringValue, "lienzo")
        XCTAssertEqual(json["items"]?.array.count, 1)
        let file = scratch.appendingPathComponent("x.json")
        let written = ok("export", "X", "-o", file.path)
        XCTAssertEqual(written["format"]?.stringValue, "json", "format inferred from the extension")
        XCTAssertEqual(written["bytes"]?.int, try Data(contentsOf: file).count)
    }

    func test_referenceForms_pathIdPrefixTitleDeepLink() {
        let board = makeBoard("Forms")
        let note = makeNote("Forms", "Some card")
        XCTAssertEqual(ok("cat", note)["item"]?["id"]?.stringValue, note)
        XCTAssertEqual(ok("cat", String(note.prefix(6)))["item"]?["id"]?.stringValue, note)
        XCTAssertEqual(ok("cat", "Forms#Some card")["item"]?["id"]?.stringValue, note)
        XCTAssertEqual(ok("cat", "/Forms#some card")["item"]?["id"]?.stringValue, note)
        XCTAssertEqual(ok("cat", "lienzo://b/\(board)#\(note)")["item"]?["id"]?.stringValue, note)
        XCTAssertEqual(ok("ls", "lienzo://b/\(board)")["board"]?["id"]?.stringValue, board)
        fails(["cat", "Forms"], code: "invalid", exit: 2)
    }

    func test_textFormat_isHumanReadable() {
        makeBoard("T")
        let r = run(["add", "note", "T", "Readable", "--format", "text"])
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.stdoutText.hasPrefix("Added [note] Readable"))
        XCTAssertTrue(run(["boards", "--format", "text"]).stdoutText.contains("T  `"))
        XCTAssertTrue(run(["ls", "T", "--format", "md"]).stdoutText.contains("Readable"))
    }

    // MARK: Text elements with their own size

    func test_fontSize_addEditShowAndErrors() {
        makeBoard("Rótulos")
        // A size alone makes free text, as wide as it needs to wrap like a default one (260 × 48 / 18).
        let added = ok("add", "note", "Rótulos", "Lanzamiento", "--font-size", "48")
        let id = added["item"]?["id"]?.stringValue ?? ""
        XCTAssertEqual(added["item"]?["content"]?["look"]?.stringValue, "text")
        XCTAssertEqual(added["item"]?["content"]?["fontSize"]?.doubleValue, 48)
        XCTAssertEqual(added["item"]?["w"]?.doubleValue, 693)
        XCTAssertTrue(run(["cat", id, "--format", "text"]).stdoutText.contains("font size 48"))
        // Edit: the width follows the letters unless --w is given; 'default' resets.
        XCTAssertEqual(ok("edit", id, "--font-size", "96")["item"]?["w"]?.doubleValue, 1386)
        let reset = ok("edit", id, "--font-size", "default", "--w", "400")
        XCTAssertNil(reset["item"]?["content"]?["fontSize"])
        XCTAssertEqual(reset["item"]?["w"]?.doubleValue, 400)
        ok("edit", id, "--font-size", "30")
        let shown = ok("show", "Rótulos", "--format", "json")
        XCTAssertEqual(shown["items"]?.array.first?["content"]?["fontSize"]?.doubleValue, 30)
        // Out of range, not a number, or not a text element.
        fails(["edit", id, "--font-size", "401"], code: "invalid", exit: 2)
        fails(["edit", id, "--font-size", "big"], code: "invalid", exit: 2)
        fails(["add", "note", "Rótulos", "x", "--element", "sticky", "--font-size", "30"], code: "invalid", exit: 2)
        ok("edit", id, "--element", "sticky")
        XCTAssertNil(ok("show", "Rótulos", "--format", "json")["items"]?.array.first?["content"]?["fontSize"], "another element drops the size")
        fails(["edit", id, "--font-size", "30"], code: "invalid", exit: 2)
    }
}

