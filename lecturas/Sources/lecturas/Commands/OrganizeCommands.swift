import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

struct CategoryCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "category", abstract: "Categorías: list, create, rename, delete.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "list | create <nombre> | rename <categoría> <nuevo> | delete <categoría>") var args: [String] = ["list"]
    @Flag(name: .long, help: "Confirmar delete sin preguntar.") var yes = false

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        let action = args.first ?? "list"
        func listing() throws {
            let cats = try library.categories()
            ctx.emit(json: .object(["categories": .array(cats.map(\.json))]),
                     text: table(cats.map { [$0.category.id, $0.category.name, $0.category.builtin == nil ? "" : "de fábrica", "\($0.books)"] }))
        }
        switch (action, args.count) {
        case ("list", 1): try listing()
        case ("create", 2):
            let c = try library.createCategory(args[1])
            ctx.emit(json: CategoryCount(category: c, books: 0).json, text: "Categoría creada: \(c.name)")
        case ("rename", 3):
            let c = try library.renameCategory(args[1], to: args[2])
            ctx.emit(json: CategoryCount(category: c, books: try library.categories().first { $0.category.id == c.id }?.books ?? 0).json, text: "Categoría renombrada: \(c.name)")
        case ("delete", 2):
            let c = try library.requireCategory(args[1])
            if !yes && !confirm("¿Borrar la categoría «\(c.name)»? Sus libros pasan a «Libros».") { throw LibretaErrorCancelled.error }
            let r = try library.deleteCategory(args[1])
            ctx.emit(json: .object(["deleted": CategoryCount(category: r.category, books: 0).json, "moved": .int(r.moved)]),
                     text: "Categoría borrada: \(r.category.name) (\(r.moved) libros pasaron a «Libros»)")
        default:
            throw ValidationError("Uso: lecturas category list | create <nombre> | rename <categoría> <nuevo> | delete <categoría>")
        }
    }
}

struct TagCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tag", abstract: "Etiquetas: list, create, rename, delete.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "list | create <etiqueta> | rename <etiqueta> <nueva> | delete <etiqueta>") var args: [String] = ["list"]
    @Flag(name: .long, help: "rename: unir con la etiqueta existente.") var merge = false
    @Flag(name: .long, help: "Confirmar delete sin preguntar.") var yes = false

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        let action = args.first ?? "list"
        switch (action, args.count) {
        case ("list", 1):
            let tags = try library.tags()
            ctx.emit(json: .object(["tags": .array(tags.map(\.json))]),
                     text: tags.isEmpty ? "No hay etiquetas." : table(tags.map { [$0.tag.id, $0.tag.name, "\($0.books)"] }))
        case ("create", 2):
            let t = try library.createTag(args[1])
            ctx.emit(json: TagCount(tag: t, books: 0).json, text: "Etiqueta creada: \(t.name)")
        case ("rename", 3):
            let t = try library.renameTag(args[1], to: args[2], merge: merge)
            let n = try library.tags().first { $0.tag.id == t.id }?.books ?? 0
            ctx.emit(json: TagCount(tag: t, books: n).json, text: "Etiqueta renombrada: \(t.name)")
        case ("delete", 2):
            let t = try library.requireTag(args[1])
            if !yes && !confirm("¿Borrar la etiqueta «\(t.name)»?") { throw LibretaErrorCancelled.error }
            let n = try library.tags().first { $0.tag.id == t.id }?.books ?? 0
            try library.deleteTag(args[1])
            ctx.emit(json: .object(["deleted": TagCount(tag: t, books: n).json]), text: "Etiqueta borrada: \(t.name)")
        default:
            throw ValidationError("Uso: lecturas tag list | create <etiqueta> | rename <etiqueta> <nueva> | delete <etiqueta>")
        }
    }
}
