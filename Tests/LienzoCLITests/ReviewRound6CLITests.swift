import Foundation
import LienzoCore
import XCTest

/// CLI regressions found in review round 6.
final class ReviewRound6CLITests: CLITestCase {
    /// Finding: a global `--format json` written before the subcommand was hoisted to the end of the arguments, where it
    /// overrode `export`'s own `--format` and the `-o x.lienzo` extension: the .lienzo file came out as JSON, without
    /// image bytes. A global --format before `export` now only sets how the command reports.
    func test_globalFormatBeforeExportKeepsTheFileFormat() throws {
        makeBoard("Viaje")
        let png = try writeFile("foto.png", Self.pngData)
        ok("add", "image", "Viaje", png.path)

        let file = scratch.appendingPathComponent("viaje.lienzo")
        let out = okArgs(["--format", "json", "export", "Viaje", "-o", file.path])
        XCTAssertEqual(out["format"]?.stringValue, "lienzo", "\(out)")
        XCTAssertNotNil(try LienzoArchive.decode(Data(contentsOf: file)).assets.first?.data, ".lienzo keeps the image bytes")

        // `--format=json`, other global options too; export's own --format still wins.
        let again = scratch.appendingPathComponent("otra.lienzo")
        XCTAssertEqual(okArgs(["--format=json", "--actor", "claude", "export", "Viaje", "-o", again.path])["format"]?.stringValue, "lienzo")
        let asJSON = scratch.appendingPathComponent("plano.lienzo")
        XCTAssertEqual(okArgs(["--format", "json", "export", "Viaje", "--format", "json", "-o", asJSON.path])["format"]?.stringValue, "json")

        // A global --format text reports in text.
        let text = run(["--format", "text", "export", "Viaje", "-o", scratch.appendingPathComponent("t.lienzo").path])
        XCTAssertEqual(text.status, 0, text.stderr)
        XCTAssertTrue(text.stdoutText.hasPrefix("Exported /Viaje as lienzo"), text.stdoutText)

        // Other commands: a global --format before the subcommand still applies, and a later one still wins.
        XCTAssertTrue(run(["--format", "md", "ls", "Viaje"]).stdoutText.contains("Viaje"))
        let later = run(["--format", "md", "ls", "Viaje", "--format", "json"])
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: later.stdout), later.stdoutText)
    }
}
