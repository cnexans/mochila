import Foundation

/// Versions reported by the CLI and written to libraries / exchange files.
public enum LibretaVersion {
    /// Semantic version of the core and CLI.
    public static let current = "0.1.0"
    /// Current schema version (`PRAGMA user_version`); equals the number of migrations.
    public static var schema: Int { Schema.migrations.count }
    /// `.libreta` exchange format version written by `exportNotebook`; import accepts `1...exchange`.
    public static let exchange = 1
}
