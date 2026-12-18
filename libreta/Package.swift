// swift-tools-version:5.10
import PackageDescription

// Libreta: core library (LibretaCore), the `libreta` CLI and their tests. The apps live in App/ (XcodeGen) and
// android/ (Gradle). See docs/SPEC.md "Architecture" and docs/CORE_API.md.
let package = Package(
    name: "Libreta",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LibretaCore", targets: ["LibretaCore"]),
        // Personal-device sync adapter (docs/2026/12-15-sincronizacion-local). Lecturas never depends on it.
        .library(name: "LibretaSync", targets: ["LibretaSync"]),
        .executable(name: "libreta", targets: ["libreta"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(name: "MochilaSync", path: "../sync"),
    ],
    targets: [
        // Foundation, SQLite3, CoreGraphics, ImageIO, CryptoKit and JavaScriptCore only (no AppKit/UIKit/SwiftUI).
        .target(
            name: "LibretaCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // LibretaCore + MochilaSyncCore (no network code): mapping, export, apply.
        .target(
            name: "LibretaSync",
            dependencies: ["LibretaCore", .product(name: "MochilaSyncCore", package: "MochilaSync")]
        ),
        .executableTarget(
            name: "libreta",
            dependencies: [
                "LibretaCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                // `libreta sync …` (CLI only; Lecturas never links these).
                "LibretaSync",
                .product(name: "MochilaSyncNet", package: "MochilaSync"),
            ]
        ),
        .testTarget(
            name: "LibretaCoreTests",
            dependencies: ["LibretaCore", "LibretaSync", .product(name: "MochilaSyncCore", package: "MochilaSync")]
        ),
        .testTarget(
            name: "LibretaCLITests",
            dependencies: ["LibretaCore", "libreta"]
        ),
    ]
)
