import Foundation
import LibretaCore

/// Lecturas reuses LibretaCore's error type and its JSON shape (`{"error":{code,message,hint?}}`); these build the
/// common ones with Spanish messages.
enum LibretaErrorFactory {
    static func io(_ message: String, _ error: Error) -> LibretaError {
        LibretaError(.io, "\(message): \(SystemErrorText.spanish(error))")
    }

    static let cancelled = LibretaError(.conflict, "Cancelado")

    static func notFound(_ message: String, hint: String? = nil) -> LibretaError { LibretaError(.notFound, message, hint: hint) }

    static func invalid(_ message: String, hint: String? = nil) -> LibretaError { LibretaError(.invalid, message, hint: hint) }
}

extension LibretaError {
    /// True for the error a cancelled step throws.
    public var isCancellation: Bool { code == .conflict && message == "Cancelado" }
}

/// The error stub APIs throw until their owners implement them (Reader/ and Notes/; docs/CORE_API.md «Stubs»).
public enum StubError {
    public static func notYet(_ feature: String) -> LibretaError {
        LibretaError(.invalid, "Todavía no está disponible: \(feature)", hint: "Esta parte de Lecturas está en construcción")
    }
}

/// Spanish text for errors that come from the system (Foundation's `CocoaError`, POSIX `errno`), so a message never
/// mixes in the system's English («The file “x” doesn't exist.»; review round 2). Unknown errors read «error de
/// lectura o escritura» (as Kotlin's `SystemErrorText`).
public enum SystemErrorText {
    public static func spanish(_ error: Error) -> String {
        if let e = error as? LibretaError { return e.message }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain,
               let text = posix(Int32(underlying.code)) { return text }
            switch CocoaError.Code(rawValue: ns.code) {
            case .fileNoSuchFile, .fileReadNoSuchFile: return "el archivo no existe"
            case .fileReadNoPermission, .fileWriteNoPermission: return "no hay permiso para usarlo"
            case .fileReadCorruptFile: return "el archivo está dañado"
            case .fileReadTooLarge: return "el archivo es demasiado grande"
            case .fileReadInvalidFileName, .fileWriteInvalidFileName: return "el nombre del archivo no es válido"
            case .fileReadUnsupportedScheme, .fileWriteUnsupportedScheme: return "esa ubicación no se puede usar"
            case .fileReadInapplicableStringEncoding, .fileWriteInapplicableStringEncoding: return "la codificación del texto no es válida"
            case .fileWriteOutOfSpace: return "no hay espacio suficiente"
            case .fileWriteVolumeReadOnly: return "el disco es de solo lectura"
            case .fileWriteFileExists: return "ya existe un archivo con ese nombre"
            case .fileLocking: return "el archivo está bloqueado"
            case .fileReadUnknown, .fileWriteUnknown: return "error de lectura o escritura"
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain, let text = posix(Int32(ns.code)) { return text }
        return "error de lectura o escritura"
    }

    /// The common `errno` values in Spanish (nil for others).
    public static func posix(_ code: Int32) -> String? {
        switch code {
        case ENOENT: return "el archivo no existe"
        case EACCES, EPERM: return "no hay permiso para usarlo"
        case ENOSPC: return "no hay espacio suficiente"
        case EROFS: return "el disco es de solo lectura"
        case EEXIST: return "ya existe un archivo con ese nombre"
        case EISDIR: return "es una carpeta, no un archivo"
        case ENOTDIR: return "una parte de la ruta no es una carpeta"
        case ENAMETOOLONG: return "el nombre es demasiado largo"
        case EIO: return "error de lectura o escritura del disco"
        case EMFILE, ENFILE: return "hay demasiados archivos abiertos"
        case EFBIG: return "el archivo es demasiado grande"
        case EDQUOT: return "se superó la cuota del disco"
        default: return nil
        }
    }
}
