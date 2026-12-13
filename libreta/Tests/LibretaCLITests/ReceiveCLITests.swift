import Foundation
import LibretaCore
import XCTest

/// `libreta import` of packages sent by another app (docs/SPEC.md «Receiving notes from Lecturas», LR2, LR7).
final class ReceiveCLITests: CLITestCase {
    func archive(_ name: String) -> String {
        LibretaBinary.packageRoot.appendingPathComponent("conformance/archives/\(name)").path
    }

    func test_importReceivesAppendsAndSkips() throws {
        // First package: the notebook is created.
        let first = ok("import", archive("lecturas-a.libreta"))
        let id = try XCTUnwrap(first["notebook"]?["id"]?.stringValue)
        XCTAssertEqual(first["notebook"]?["title"]?.stringValue, "Notas — Física universitaria, vol. 2")
        XCTAssertEqual(first["received"]?["created"]?.boolValue, true)
        XCTAssertEqual(first["received"]?["appended"]?.intValue, 2)
        XCTAssertEqual(first["received"]?["skipped"]?.intValue, 0)
        XCTAssertEqual(first["received"]?["source"]?.stringValue, "Lecturas")
        let pages = try XCTUnwrap(first["received"]?["pages"]?.arrayValue?.compactMap(\.stringValue))
        XCTAssertEqual(pages.count, 2)
        XCTAssertNil(first["pageCount"], "the plain-import shape is only for plain files")

        // Same package again: nothing (LR2), with the human wording.
        let again = run(["import", archive("lecturas-a.libreta")])
        XCTAssertEqual(again.status, 0, again.stderr)
        XCTAssertEqual(again.text, "Ya estaban en «Notas — Física universitaria, vol. 2»: 2 páginas de Lecturas\n")
        // A later package: only the new sheets, at the end.
        let later = run(["import", archive("lecturas-b.libreta")])
        XCTAssertEqual(later.text, "Se agregaron 2 páginas de Lecturas a «Notas — Física universitaria, vol. 2»\n")
        let shown = ok("show", id)
        XCTAssertEqual(shown["pages"]?.arrayValue?.count, 4)
        XCTAssertEqual(Array(shown["pages"]?.arrayValue?.prefix(2).compactMap { $0["id"]?.stringValue } ?? []), pages)
        XCTAssertEqual(ok("list")["notebooks"]?.arrayValue?.count, 1)

        // --as-new: a plain import as a new notebook (append ignored).
        let asNew = ok("import", archive("lecturas-a.libreta"), "--as-new")
        XCTAssertEqual(asNew["pageCount"]?.intValue, 2)
        XCTAssertNil(asNew["received"])
        XCTAssertNotEqual(asNew["notebook"]?["id"]?.stringValue, id)
        XCTAssertEqual(ok("list")["notebooks"]?.arrayValue?.count, 2)
        XCTAssertEqual(ok("check")["integrity"]?.stringValue, "ok")
    }

    func test_createdMessageFolderAndPlainFiles() throws {
        ok("new", "folder", "Lecturas")
        let created = run(["import", archive("lecturas-other.libreta"), "--folder", "Lecturas"])
        XCTAssertEqual(created.status, 0, created.stderr)
        XCTAssertEqual(created.text, "Se creó «Notas — Cálculo» con 1 página de Lecturas\n")
        XCTAssertEqual(ok("list", "--folder", "Lecturas")["notebooks"]?.arrayValue?.count, 1)
        // Plain files keep the plain shape.
        let plain = ok("import", archive("basic.libreta"))
        XCTAssertEqual(plain["pageCount"]?.intValue, 3)
        XCTAssertNil(plain["received"])
    }

    func test_malformedAppendIsInvalidAndWritesNothing() throws {
        var root = try JSONValue.parse(Data(contentsOf: URL(fileURLWithPath: archive("lecturas-a.libreta")))).objectValue!
        var append = root["append"]!.objectValue!
        append["items"] = .array(Array(append["items"]!.arrayValue!.reversed()))
        root["append"] = .object(append)
        let bad = scratch.appendingPathComponent("bad.libreta")
        try CanonicalJSON.data(.object(root)).write(to: bad)
        let err = fails(["import", bad.path], code: "invalid", exit: 4)
        XCTAssertEqual(err["message"]?.stringValue, "El archivo .libreta no es válido: append.items no coincide con las páginas del archivo")
        XCTAssertEqual(ok("list")["notebooks"]?.arrayValue?.count, 0)
        // --as-new does not look at append.
        XCTAssertEqual(ok("import", bad.path, "--as-new")["pageCount"]?.intValue, 2)
    }
}
