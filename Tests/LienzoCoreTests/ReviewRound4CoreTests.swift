import XCTest
import Foundation
@testable import LienzoCore

/// Regressions of the stage 1 review, round 4: the card structure of crafted `.lienzo` files, canonical asset base64,
/// paste detection of file names, and `LIENZO_NO_NETWORK` for image downloads. The conformance corpus (s14, pure url
/// cases) pins the same behavior for the Kotlin port.
final class ReviewRound4CoreTests: LienzoTestCase {
    private func board(_ id: String, _ title: String, parent: String? = nil) -> Board {
        Board(id: id, title: title, parentId: parent, permission: .free, createdAt: Date(timeIntervalSince1970: 0),
              updatedAt: Date(timeIntervalSince1970: 0), updatedBy: user, version: 1, deleted: false)
    }

    private func card(_ id: String, on boardId: String, _ kind: ItemKind, _ content: ItemContent,
                      parent: String? = nil, z: Int = 0) -> Item {
        Item(id: id, boardId: boardId, kind: kind, x: 0, y: 0, w: 220, h: nil, z: z, color: nil, parentItemId: parent,
             sortIndex: 0, content: content, createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0),
             updatedBy: user, version: 1, deleted: false)
    }

    private func connection(_ id: String, on boardId: String, _ from: String, _ to: String) -> Connection {
        Connection(id: id, boardId: boardId, fromId: from, toId: to, label: nil, color: nil, style: nil,
                   createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0), updatedBy: user,
                   version: 1, deleted: false)
    }

    private func importArchive(_ archive: LienzoArchive) throws -> ArchiveImportResult {
        try store.write(actor: user) { try $0.importArchive(archive, parentId: nil) }.value
    }

    // MARK: Crafted card structure

    func testColumnMembershipThatWouldHideCardsIsDropped() throws {
        let r = "rrrrrrrrrr"
        let archive = LienzoArchive(root: r, boards: [board(r, "R")], items: [
            card("selfcolumn", on: r, .column, .column("Auto"), parent: "selfcolumn"),
            card("cyclecolaa", on: r, .column, .column("A"), parent: "cyclecolbb"),
            card("cyclecolbb", on: r, .column, .column("B"), parent: "cyclecolaa"),
            card("hostnote22", on: r, .note, .note("Anfitriona")),
            card("guestnote2", on: r, .note, .note("Invitada"), parent: "hostnote22"),
        ], connections: [], assets: [])
        let result = try importArchive(archive)
        let items = try store.items(in: result.rootBoardId)
        XCTAssertEqual(items.count, 5)
        XCTAssertTrue(items.allSatisfy { $0.parentItemId == nil }, "\(items.map { ($0.kind, $0.parentItemId) })")
        // Every card is drawn: top-level frames cover all of them.
        XCTAssertEqual(Geometry.frames(of: items).count, 5)
        XCTAssertTrue(try store.renderMarkdown(boardId: result.rootBoardId).contains("Invitada"))
    }

    func testConnectionsAcrossBoardsAndSelfConnectionsAreSkipped() throws {
        let r = "rrrrrrrrrr", s = "ssssssssss"
        let archive = LienzoArchive(root: r, boards: [board(r, "R"), board(s, "S", parent: r)], items: [
            card("aaaaaaaaaa", on: r, .note, .note("A")),
            card("bbbbbbbbbb", on: s, .note, .note("B")),
            card("cccccccccc", on: s, .note, .note("C")),
        ], connections: [
            connection("connxboard", on: r, "aaaaaaaaaa", "bbbbbbbbbb"),
            connection("connwrongb", on: r, "bbbbbbbbbb", "cccccccccc"),
            connection("connselfaa", on: r, "aaaaaaaaaa", "aaaaaaaaaa"),
            connection("conngood22", on: s, "bbbbbbbbbb", "cccccccccc"),
        ], assets: [])
        let result = try importArchive(archive)
        XCTAssertEqual(result.connectionCount, 1)
        XCTAssertTrue(try store.connections(in: result.rootBoardId).isEmpty)
        XCTAssertEqual(try store.connections(in: XCTUnwrap(result.idMap[s])).count, 1)
        XCTAssertFalse(try store.renderMarkdown(boardId: result.rootBoardId).contains("→"))
    }

    func testBoardCardPointingAtItsAncestorBecomesARefAndCannotDeleteIt() throws {
        let r = "rrrrrrrrrr", s = "ssssssssss"
        let archive = LienzoArchive(root: r, boards: [board(r, "R"), board(s, "S", parent: r)], items: [
            card("cardofsub2", on: r, .board, ItemContent(linkedBoardId: s)),
            card("secondcard", on: r, .board, ItemContent(linkedBoardId: s)),
            card("upwardcard", on: s, .board, ItemContent(linkedBoardId: r)),
        ], connections: [], assets: [])
        let result = try importArchive(archive)
        let kinds = Dictionary(uniqueKeysWithValues: try ["cardofsub2", "secondcard", "upwardcard"].map {
            ($0, try XCTUnwrap(store.item(XCTUnwrap(result.idMap[$0]))).kind)
        })
        XCTAssertEqual(kinds, ["cardofsub2": .board, "secondcard": .ref, "upwardcard": .ref])
        _ = try store.write(actor: user) { try $0.delete([try XCTUnwrap(result.idMap["upwardcard"])], withBoards: true) }
        XCTAssertNotNil(try store.board(result.rootBoardId))
        XCTAssertNotNil(try store.board(XCTUnwrap(result.idMap[s])))
    }

    func testImportedZIsClampedToTheIntegerFieldRange() throws {
        let r = "rrrrrrrrrr"
        let archive = LienzoArchive(root: r, boards: [board(r, "R")], items: [card("highzcard2", on: r, .note, .note("z"), z: .max)],
                                    connections: [], assets: [])
        let result = try importArchive(archive)
        XCTAssertEqual(try store.items(in: result.rootBoardId).first?.z, Int(Geometry.maxIntegerField))
        // The next card stacks above it without overflowing.
        let next = try store.write(actor: user) { try $0.addNote(to: result.rootBoardId, text: "encima") }.value
        XCTAssertEqual(next.z, Int(Geometry.maxIntegerField) + 1)
    }

    // MARK: Base64

    func testOnlyCanonicalBase64IsAccepted() throws {
        XCTAssertTrue(Base64Text.isCanonical("YQ=="))
        XCTAssertTrue(Base64Text.isCanonical("YWJj"))
        XCTAssertTrue(Base64Text.isCanonical(""))
        for bad in ["YQ", "YQ=", "YWJj====", "YWJj=", "YQ=a", "YW=I", "YW\nJj", " YWJj", "YWJ-"] {
            XCTAssertFalse(Base64Text.isCanonical(bad), bad)
        }
        let png = pngData(width: 1, height: 1)
        let sha = AssetInspector.sha256(png)
        let r = "rrrrrrrrrr"
        var archive = LienzoArchive(root: r, boards: [board(r, "R")], items: [card("imagecard2", on: r, .image, ItemContent(assetId: sha))],
                                    connections: [], assets: [ArchiveAsset(id: sha, mime: "image/png", data: png.base64EncodedString() + "====")])
        assertLienzoError(.invalid) { _ = try self.importArchive(archive) }
        archive.assets[0].data = png.base64EncodedString()
        XCTAssertEqual(try importArchive(archive).assetCount, 1)
    }

    // MARK: Paste detection

    func testFileNamesAreNotLinks() {
        for name in ["README.md", "package.json", "node.js", "SKILL.md", "index.html", "Info.plist", "config.yaml",
                     "notes.txt", "Mr.Smith", "Lienzo.app", "notes.txt/x"] {
            XCTAssertFalse(URLTools.looksLikeURL(name), name)
        }
        for url in ["example.com", "claude.ai", "www.lienzo.app", "midominio.es/precios", "example.museum/x",
                    "https://README.md", "sub.domain.example.org/a/b"] {
            XCTAssertTrue(URLTools.looksLikeURL(url), url)
        }
    }

    // MARK: LIENZO_NO_NETWORK

    func testNetworkPolicyReadsTheEnvironment() {
        XCTAssertFalse(NetworkPolicy.isEnabled(environment: ["LIENZO_NO_NETWORK": "1"]))
        XCTAssertFalse(NetworkPolicy.isEnabled(environment: ["LIENZO_NO_NETWORK": "TRUE"]))
        XCTAssertTrue(NetworkPolicy.isEnabled(environment: ["LIENZO_NO_NETWORK": "0"]))
        XCTAssertTrue(NetworkPolicy.isEnabled(environment: [:]))
    }

    func testImageDownloadIsRefusedWhenTheNetworkIsDisabled() async throws {
        let previous = ProcessInfo.processInfo.environment["LIENZO_NO_NETWORK"]
        setenv("LIENZO_NO_NETWORK", "1", 1)
        defer { if let previous { setenv("LIENZO_NO_NETWORK", previous, 1) } else { unsetenv("LIENZO_NO_NETWORK") } }
        do {
            _ = try await store.importAsset(remoteURL: URL(string: "https://lienzo-no-network.invalid/x.png")!)
            XCTFail("expected a network error")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .network)
            XCTAssertTrue(e.message.contains("network disabled"), e.message)
        }
        // Local files still import.
        let file = home.appendingPathComponent("local.png")
        try pngData(width: 2, height: 2).write(to: file)
        let local = try await store.importAsset(remoteURL: file)
        XCTAssertEqual(local.width, 2)
    }
}
