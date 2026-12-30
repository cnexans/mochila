import Foundation
import LienzoCore
import XCTest

/// `lienzo folders|folder …`, `board new --folder`, `mv --folder|--parent /` and the MCP folder tools
/// (docs/SPEC.md «Folders»).
final class FolderCLITests: CLITestCase {
    func openStore() throws -> LienzoStore {
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        return store
    }

    func testCreateNestListRenameAndMoveFolders() throws {
        let research = ok("folder", "new", "Investigación")["folder"]?["id"]?.stringValue
        let papers = ok("folder", "new", "Papers", "--parent", "/Investigación")["folder"]
        XCTAssertEqual(papers?["path"]?.stringValue, "/Investigación/Papers")
        XCTAssertEqual(papers?["parentId"]?.stringValue, research)
        let list = ok("folders").array
        XCTAssertEqual(list.compactMap { $0["path"]?.stringValue }, ["/Investigación", "/Investigación/Papers"])
        XCTAssertEqual(list.first?["folderCount"]?.int, 1)
        _ = ok("folder", "rename", "/Investigación/Papers", "Artículos")
        XCTAssertEqual(ok("folders").array.last?["path"]?.stringValue, "/Investigación/Artículos")
        _ = ok("folder", "mv", "Artículos", "--parent", "/")
        XCTAssertEqual(ok("folders").array.compactMap { $0["path"]?.stringValue }, ["/Artículos", "/Investigación"])
        _ = fails(["folder", "new", "a/b"], code: "invalid", exit: 2)
        _ = fails(["folder", "rename", "Nada", "X"], code: "not_found", exit: 3)
    }

    func testFolderCyclesFailWithExitCode6() throws {
        _ = ok("folder", "new", "A")
        _ = ok("folder", "new", "B", "--parent", "A")
        let err = fails(["folder", "mv", "A", "--parent", "/A/B"], code: "cycle", exit: 6)
        XCTAssertTrue(err["message"]?.stringValue?.contains("inside itself") ?? false)
        let parent = makeBoard("Padre")
        let child = makeBoard("Hijo", parent: parent)
        _ = fails(["mv", parent, "--parent", child], code: "cycle", exit: 6)
    }

    func testBoardsMoveBetweenTheRootFoldersAndBoards() throws {
        _ = ok("folder", "new", "Proyectos")
        let created = ok("board", "new", "Lecturas", "--folder", "Proyectos")
        XCTAssertEqual(created["folderPath"]?.stringValue, "/Proyectos")
        XCTAssertNil(created["card"], "a board in a folder has no board card")
        let lecturas = try XCTUnwrap(created["board"]?["id"]?.stringValue)
        let parent = makeBoard("Padre")
        let child = makeBoard("Hijo", parent: parent)

        let moved = ok("mv", child, "--folder", "/Proyectos")
        XCTAssertEqual(moved["path"]?.stringValue, "/Hijo")
        XCTAssertEqual(moved["folderPath"]?.stringValue, "/Proyectos")
        let store = try openStore()
        XCTAssertNil(try store.board(child)?.parentId)
        XCTAssertEqual(try store.items(in: parent).filter { $0.kind == .board }.count, 0)

        let boards = ok("boards").array
        XCTAssertEqual(boards.first { $0["id"]?.stringValue == child }?["folderId"]?.stringValue, try store.resolveFolder("Proyectos").id)
        XCTAssertEqual(boards.first { $0["id"]?.stringValue == parent }?["folderId"], .null)

        _ = ok("mv", child, "--parent", lecturas)
        XCTAssertEqual(try store.board(child)?.parentId, lecturas)
        XCTAssertNil(try store.board(child)?.folderId)
        _ = ok("mv", lecturas, "--parent", "/")
        XCTAssertNil(try store.board(lecturas)?.folderId, "--parent / is the root, outside any folder")
        _ = fails(["mv", lecturas], code: "invalid", exit: 2)
        _ = fails(["mv", lecturas, "--parent", "/", "--folder", "Proyectos"], code: "invalid", exit: 2)
        _ = fails(["board", "new", "X", "--parent", parent, "--folder", "Proyectos"], code: "invalid", exit: 2)
    }

    func testTextTreeAndBoardsShowFoldersFirst() throws {
        _ = ok("folder", "new", "Carpeta")
        _ = ok("board", "new", "Dentro", "--folder", "Carpeta")
        _ = makeBoard("Afuera")
        let tree = run(["tree", "--format", "text"]).stdoutText
        let lines = tree.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.first?.hasPrefix("Carpeta/") ?? false, tree)
        XCTAssertTrue(lines.contains { $0.hasPrefix("  /Dentro") }, tree)
        XCTAssertTrue(lines.contains { $0.hasPrefix("/Afuera") }, tree)
        let boards = run(["boards", "--format", "text"]).stdoutText
        XCTAssertTrue(boards.hasPrefix("Carpeta/"), boards)
        XCTAssertTrue(boards.contains("\n  Dentro"), boards)
    }

    func testDeleteFolderUndoAndTrashRestore() throws {
        let top = try XCTUnwrap(ok("folder", "new", "Top")["folder"]?["id"]?.stringValue)
        _ = ok("folder", "new", "Sub", "--parent", "Top")
        let board = try XCTUnwrap(ok("board", "new", "B", "--folder", "/Top/Sub")["board"]?["id"]?.stringValue)
        _ = makeNote(board, "nota")
        let deleted = ok("folder", "rm", "Top", "--actor", "user")
        XCTAssertEqual(deleted["deleted"]?["folders"]?.array.count, 2)
        XCTAssertEqual(deleted["deleted"]?["boards"]?.array.count, 1)
        let batch = try XCTUnwrap(deleted["batch"]?.stringValue)
        XCTAssertEqual(ok("folders").array.count, 0)
        let entries = ok("trash", "list")["entries"]?.array ?? []
        XCTAssertEqual(entries.compactMap { $0["entity"]?.stringValue }, ["folder"])
        XCTAssertTrue(run(["trash", "list", "--format", "text"]).stdoutText.contains("carpeta  Top"))

        _ = ok("undo", batch)
        XCTAssertEqual(ok("folders").array.count, 2)
        let store = try openStore()
        XCTAssertEqual(try store.items(in: board).count, 1)

        _ = ok("folder", "rm", "Top", "--actor", "user")
        _ = ok("trash", "restore", top)
        XCTAssertEqual(ok("folders").array.compactMap { $0["path"]?.stringValue }, ["/Top", "/Top/Sub"])
        XCTAssertEqual(try store.board(board)?.folderId, try store.resolveFolder("/Top/Sub").id)
    }

    func testMCPFolderTools() throws {
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize()
        let folder = try mcp.callJSON("create_folder", ["title": .string("Agente"), "intent": .string("organize")])
        let folderId = try XCTUnwrap(folder["folder"]?["id"]?.stringValue)
        _ = try mcp.callJSON("create_folder", ["title": .string("Sub"), "parent": .string("/Agente")])
        let board = try mcp.callJSON("create_board", ["title": .string("Notas"), "folder": .string("/Agente/Sub")])
        let boardId = try XCTUnwrap(board["board"]?["id"]?.stringValue)
        let listed = try mcp.callJSON("list_folders", [:])
        XCTAssertEqual(listed.array.compactMap { $0["path"]?.stringValue }, ["/Agente", "/Agente/Sub"])
        _ = try mcp.callJSON("rename_folder", ["folder": .string("Sub"), "title": .string("Hijos")])
        let moved = try mcp.callJSON("move_board", ["board": .string(boardId), "folder": .string(folderId)])
        XCTAssertEqual(moved["folderPath"]?.stringValue, "/Agente")
        let cycle = try mcp.call("move_folder", ["folder": .string("Agente"), "parent": .string("/Agente/Hijos")])
        XCTAssertTrue(cycle.isError)
        XCTAssertTrue(cycle.text.contains("\"cycle\""), cycle.text)
        let neither = try mcp.call("move_board", ["board": .string(boardId)])
        XCTAssertTrue(neither.isError)
        let gone = try mcp.callJSON("delete_folder", ["folder": .string("Agente")])
        XCTAssertEqual(gone["deleted"]?["boards"]?.array.count, 1)
        XCTAssertEqual(try mcp.callJSON("list_folders", [:]).array.count, 0)
    }
}
