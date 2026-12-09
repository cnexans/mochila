import ArgumentParser
import Foundation
import LienzoCore

struct SkillCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill",
        abstract: "Install or print the bundled Claude Code skill.",
        subcommands: [Install.self, Show.self])

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "install",
            abstract: "Write the skill to <dir>/lienzo/ (SKILL.md + examples/). Overwrites a previous install.")

        @Option(help: ArgumentHelp("Skills directory.", valueName: "dir")) var dir: String = "~/.claude/skills"
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            let target = Parse.fileURL(dir).appendingPathComponent("lienzo", isDirectory: true)
            let fm = FileManager.default
            var written: [String] = []
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                for file in EmbeddedSkill.files {
                    let url = target.appendingPathComponent(file.path)
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(file.contents.utf8).write(to: url, options: .atomic)
                    written.append(url.path)
                }
            } catch {
                throw LienzoError(.io, "cannot install the skill into \(target.path): \(error.localizedDescription)")
            }
            ctx.emit(Output(json: .object(["installed": .string(target.path), "files": .array(written.map { .string($0) }),
                                           "version": .string(LienzoVersion.current)]),
                            text: "Installed the lienzo skill in \(target.path) (\(written.count) files)"))
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Print the bundled SKILL.md.")

        func run() throws {
            guard let skill = EmbeddedSkill.files.first(where: { $0.path == "SKILL.md" }) else {
                throw LienzoError(.notFound, "SKILL.md is not bundled")
            }
            Console.out(skill.contents)
        }
    }
}
