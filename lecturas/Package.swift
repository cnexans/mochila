// swift-tools-version:5.10
import PackageDescription

// Lecturas: core library (LecturasCore), the `lecturas` CLI and their tests. LecturasCore reuses LibretaCore from the
// sibling package `../libreta` (never copied). The apps live in App/ (XcodeGen) and android/ (Gradle). See
// docs/SPEC.md "Architecture" and docs/CORE_API.md.
let package = Package(
    name: "Lecturas",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LecturasCore", targets: ["LecturasCore"]),
        .executable(name: "lecturas", targets: ["lecturas"]),
    ],
    dependencies: [
        .package(name: "Libreta", path: "../libreta"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Foundation, SQLite3 (through LibretaCore's wrapper), CoreGraphics, ImageIO, CryptoKit, Compression, zlib (CRC-32) and
        // LibretaCore only (no PDFKit, WebKit, AppKit, UIKit or SwiftUI).
        .target(
            name: "LecturasCore",
            dependencies: [.product(name: "LibretaCore", package: "Libreta")],
            exclude: ["Reader/README.md", "Notes/README.md"],
            linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]
        ),
        .executableTarget(
            name: "lecturas",
            dependencies: [
                "LecturasCore",
                .product(name: "LibretaCore", package: "Libreta"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "LecturasCoreTests",
            dependencies: ["LecturasCore", .product(name: "LibretaCore", package: "Libreta")]
        ),
        .testTarget(
            name: "LecturasCLITests",
            dependencies: ["LecturasCore", "lecturas", .product(name: "LibretaCore", package: "Libreta")],
            // Read from the source tree by CLIGoldenTests (#filePath), not bundled.
            exclude: ["Golden"]
        ),
    ]
)
