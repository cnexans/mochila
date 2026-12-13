import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

struct LecturasCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "lecturas",
        abstract: "Lecturas: tu biblioteca de libros (PDF y EPUB), sin conexión.",
        discussion: "Biblioteca: --home <carpeta>, si no $LECTURAS_HOME, si no ~/Library/Application Support/Lecturas. Todas las órdenes aceptan --json.",
        version: LecturasVersion.current,
        subcommands: [AddCommand.self, ListCommand.self, ShowCommand.self, SearchCommand.self, EditCommand.self, CoverCommand.self,
                      CategoryCommand.self, TagCommand.self, ExportCommand.self, ImportCommand.self, RemoveCommand.self,
                      CheckCommand.self, IndexCommand.self, AnnotateCommand.self, VersionCommand.self]
    )
}

struct VersionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "version", abstract: "Versiones de Lecturas, del esquema y de LibretaCore.")
    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common)
        let j: JSONValue = .object(["version": .string(LecturasVersion.current), "schema": .int(LecturasVersion.schema),
                                    "exchange": .int(LecturasVersion.exchange), "libretaCore": .string(LecturasVersion.libretaCore)])
        ctx.emit(json: j, text: "Lecturas \(LecturasVersion.current) · esquema \(LecturasVersion.schema) · .lecturas v\(LecturasVersion.exchange) · LibretaCore \(LecturasVersion.libretaCore)")
    }
}
