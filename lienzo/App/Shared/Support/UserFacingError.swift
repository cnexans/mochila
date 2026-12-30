import Foundation
import LienzoCore

/// Spanish text for errors shown in the app. LienzoCore messages are English (they are written for
/// agents and the CLI); the app maps codes and the common validation messages to Spanish.
enum UserFacingError {
    /// Hint marking errors created by the app itself, whose message is already Spanish.
    private static let appHint = "lienzo-app"

    /// An error whose (Spanish) message is shown as is.
    static func app(_ message: String) -> LienzoError {
        LienzoError(.invalid, message, hint: appHint)
    }

    static func message(for error: Error) -> String {
        guard let e = error as? LienzoError else { return error.localizedDescription }
        if e.hint == appHint { return e.message }
        let m = e.message
        switch e.code {
        case .invalid:
            return invalidMessage(m)
        case .notFound:
            if m.hasPrefix("board") { return "El tablero ya no existe" }
            if m.hasPrefix("folder") { return "La carpeta ya no existe" }
            if m.hasPrefix("batch") { return "El lote ya no existe" }
            if m.hasPrefix("asset") { return "No se encontró la imagen en la biblioteca" }
            return "El elemento ya no existe"
        case .ambiguous:
            return "La referencia es ambigua: hay varios elementos con ese nombre"
        case .readonly:
            return "Este tablero es de sólo lectura para agentes"
        case .cycle:
            if m.hasPrefix("cannot move folder") { return "No se puede mover una carpeta dentro de sí misma ni de una de sus carpetas" }
            return "No se puede mover un tablero dentro de sí mismo ni de uno de sus sub-tableros"
        case .io:
            return "No se pudo leer o escribir el archivo"
        case .database:
            if m.contains("busy") { return "La biblioteca está ocupada (otro proceso está escribiendo). Inténtalo de nuevo." }
            return "Error de la base de datos de la biblioteca"
        case .network:
            return "No se pudo descargar el contenido"
        case .conflict:
            return "No se deshizo nada: todo lo que cambió el lote se modificó después"
        }
    }

    private static let invalidMessages: [(prefix: String, spanish: String)] = [
        ("board titles cannot contain '/'", "Los títulos de tablero no pueden contener «/»"),
        ("board title cannot be empty", "El título del tablero no puede estar vacío"),
        ("folder titles cannot contain '/'", "Los nombres de carpeta no pueden contener «/»"),
        ("folder title cannot be empty", "El nombre de la carpeta no puede estar vacío"),
        ("folder titles must be a single line", "El nombre de la carpeta debe tener una sola línea"),
        ("a board inside another board cannot be in a folder", "Un sub-tablero no puede estar en una carpeta"),
        ("board titles must be a single line", "El título del tablero debe tener una sola línea"),
        ("not a YouTube URL", "No es una URL de YouTube"),
        ("invalid URL", "La URL no es válida"),
        ("not a valid URL", "La URL no es válida"),
        ("a link needs a valid URL", "La URL no es válida"),
        ("a video needs a valid URL", "La URL no es válida"),
        ("a column needs a title", "La columna necesita un título"),
        ("columns cannot be nested", "Las columnas no se pueden anidar"),
        ("cannot put a column inside itself", "Una columna no puede ir dentro de sí misma"),
        ("width must be", "El tamaño está fuera de rango"),
        ("height must be", "El tamaño está fuera de rango"),
        ("x must be", "La posición está fuera de rango"),
        ("y must be", "La posición está fuera de rango"),
        ("the offset must be finite", "La posición está fuera de rango"),
        ("cannot connect a card to itself", "Una tarjeta no se puede conectar consigo misma"),
    ]

    private static func invalidMessage(_ m: String) -> String {
        if let match = invalidMessages.first(where: { m.hasPrefix($0.prefix) }) { return match.spanish }
        // "<name> is not an image (…)" (`importAsset(requireImage:)`).
        if let range = m.range(of: " is not an image") {
            let name = String(m[..<range.lowerBound])
            return name.isEmpty || name == "the content" ? "El contenido no es una imagen" : "«\(name)» no es una imagen"
        }
        if m == "empty file" { return "El archivo está vacío" }
        if m.hasPrefix("not a valid .lienzo file") || m.hasPrefix("unexpected format") || m.hasPrefix("archive root board missing")
            || (m.hasPrefix("asset ") && m.hasSuffix("invalid base64 data")) {
            return "No es un archivo .lienzo válido"
        }
        if m.hasPrefix("unsupported .lienzo version") { return "El archivo .lienzo es de una versión más nueva de Lienzo" }
        if m.contains("is already undone") || m.contains("is already discarded") { return "Ese lote ya se deshizo" }
        if m.contains("not pending") { return "El lote ya no está pendiente" }
        if m.contains("another board") { return "Las tarjetas están en tableros distintos" }
        return "No se pudo completar la acción: datos no válidos"
    }
}
