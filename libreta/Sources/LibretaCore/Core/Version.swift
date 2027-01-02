import Foundation

/// Versions reported by the CLI and written to libraries / exchange files.
public enum LibretaVersion {
    /// Semantic version of the core and CLI.
    public static let current = "0.2.0"
    /// Current schema version (`PRAGMA user_version`); equals the number of migrations.
    public static var schema: Int { Schema.migrations.count }
    /// Newest `.libreta` exchange format version this core reads and writes. 3 is format 1 with second-generation paper
    /// templates; 2 was never released (the corpus pins it as a version to refuse).
    public static let exchange = 3
    public static let readableExchanges: Set<Int> = [1, 3]

    /// The version written for an archive with these papers: 1 unless one of them needs a newer Libreta, which older
    /// versions then refuse with «Actualiza Libreta» instead of an invalid-paper error.
    public static func exchange(for papers: [PaperSpec]) -> Int {
        papers.contains { $0.template.isSecondGeneration } ? 3 : 1
    }
}
