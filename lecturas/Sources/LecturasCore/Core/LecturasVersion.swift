import Foundation
import LibretaCore

/// Versions reported by the CLI (`lecturas version`) and written to libraries and `.lecturas` files.
public enum LecturasVersion {
    /// Semantic version of the core and the CLI.
    public static let current = "0.1.0"
    /// Schema version of `lecturas.db` (`PRAGMA user_version`) = the number of migrations.
    public static var schema: Int { LecturasSchema.migrations.count }
    /// `.lecturas` format version written by export; import accepts `1...exchange`.
    public static let exchange = 1
    /// LibretaCore's version, for «Acerca de» and `lecturas version`.
    public static var libretaCore: String { LibretaVersion.current }
}
