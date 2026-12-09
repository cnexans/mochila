import Foundation
import LienzoCore
import XCTest

/// `lienzo skill install` ships the repository's skill/lienzo/ (embedded in the binary).
final class SkillTests: CLITestCase {
    var skillDir: URL { LienzoBinary.packageRoot.appendingPathComponent("skill/lienzo") }
    var embeddedSource: URL { LienzoBinary.packageRoot.appendingPathComponent("Sources/lienzo/Skill/EmbeddedSkill.swift") }

    /// Skill files in the repository, relative to skill/lienzo (SKILL.md first, then examples sorted).
    func repositoryFiles() throws -> [(path: String, contents: String)] {
        let fm = FileManager.default
        var files = [(path: "SKILL.md", contents: try String(contentsOf: skillDir.appendingPathComponent("SKILL.md"), encoding: .utf8))]
        let examples = try fm.contentsOfDirectory(atPath: skillDir.appendingPathComponent("examples").path)
            .filter { $0.hasSuffix(".json") }.sorted()
        for name in examples {
            files.append((path: "examples/\(name)",
                          contents: try String(contentsOf: skillDir.appendingPathComponent("examples/\(name)"), encoding: .utf8)))
        }
        return files
    }

    /// Swift source embedding the skill (same format as the checked-in EmbeddedSkill.swift).
    static func renderEmbeddedSource(_ files: [(path: String, contents: String)]) -> String {
        var s = """
        // GENERATED from skill/lienzo/ by Tests/LienzoCLITests/SkillTests.swift — do not edit by hand.
        // Regenerate after editing the skill: LIENZO_UPDATE_EMBEDDED_SKILL=1 swift test --filter SkillTests
        // (the test fails while this file and skill/lienzo/ differ).

        /// The Claude Code skill bundled in the binary so `lienzo skill install` works without the repository.
        enum EmbeddedSkill {
            /// Files relative to the skill directory (`lienzo/`).
            static let files: [(path: String, contents: String)] = [

        """
        for f in files {
            s += "        (\"\(f.path)\", #\"\"\"\n\(f.contents)\n\"\"\"#),\n"
        }
        s += "    ]\n}\n"
        return s
    }

    func test_skillInstall_writesFilesIdenticalToRepository() throws {
        let files = try repositoryFiles()
        let expectedSource = Self.renderEmbeddedSource(files)
        let currentSource = try String(contentsOf: embeddedSource, encoding: .utf8)
        if currentSource != expectedSource {
            if ProcessInfo.processInfo.environment["LIENZO_UPDATE_EMBEDDED_SKILL"] == "1" {
                try expectedSource.write(to: embeddedSource, atomically: true, encoding: .utf8)
                XCTFail("EmbeddedSkill.swift regenerated; rebuild and run the tests again")
            } else {
                XCTFail("Sources/lienzo/Skill/EmbeddedSkill.swift is out of date with skill/lienzo/. "
                        + "Run: LIENZO_UPDATE_EMBEDDED_SKILL=1 swift test --filter SkillTests")
            }
            return
        }

        let target = scratch.appendingPathComponent("skills")
        let j = ok("skill", "install", "--dir", target.path)
        let installedDir = target.appendingPathComponent("lienzo")
        XCTAssertEqual(j["installed"]?.stringValue.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                       installedDir.standardizedFileURL.path)
        XCTAssertEqual(j["files"]?.array.count, files.count)
        for f in files {
            let installed = try String(contentsOf: installedDir.appendingPathComponent(f.path), encoding: .utf8)
            XCTAssertEqual(installed, f.contents, "\(f.path) differs from the repository")
        }
        // Reinstalling overwrites cleanly.
        ok("skill", "install", "--dir", target.path)

        let shown = run(["skill", "show"])
        XCTAssertEqual(shown.status, 0)
        XCTAssertTrue(shown.stdoutText.hasPrefix("---\nname: lienzo\n"))
    }

    func test_skillMarkdown_hasFrontmatterRulesAndRecipes() throws {
        let skill = try String(contentsOf: skillDir.appendingPathComponent("SKILL.md"), encoding: .utf8)
        let parts = skill.components(separatedBy: "---\n")
        XCTAssertGreaterThanOrEqual(parts.count, 3, "frontmatter delimited by ---")
        let frontmatter = parts[1]
        XCTAssertTrue(frontmatter.contains("name: lienzo"))
        let description = frontmatter.split(separator: "\n").first { $0.hasPrefix("description:") } ?? ""
        for trigger in ["board", "tablero", "mind map", "organiza estas ideas", "lienzo://"] {
            XCTAssertTrue(description.localizedCaseInsensitiveContains(trigger), "description mentions \(trigger)")
        }
        for must in ["show <board> --format md", "--intent", "apply", "--near", "tree", "neighbors", "backlinks",
                     "yellow", "red", "purple", "green", "Brainstorm", "reference sheet", "retro", "examples/"] {
            XCTAssertTrue(skill.localizedCaseInsensitiveContains(must), "SKILL.md mentions \(must)")
        }
    }
}
