// swift-tools-version:5.10
import PackageDescription

// Libreta: core library (LibretaCore), the `libreta` CLI and their tests. The apps live in App/ (XcodeGen) and
// android/ (Gradle). See docs/SPEC.md "Architecture" and docs/CORE_API.md.
let package = Package(
    name: "Libreta",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LibretaCore", targets: ["LibretaCore"]),
        .executable(name: "libreta", targets: ["libreta"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Foundation, SQLite3, CoreGraphics, ImageIO, CryptoKit and JavaScriptCore only (no AppKit/UIKit/SwiftUI).
        .target(
            name: "LibretaCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "libreta",
            dependencies: [
                "LibretaCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "LibretaCoreTests",
            dependencies: ["LibretaCore"]
        ),
        .testTarget(
            name: "LibretaCLITests",
            dependencies: ["LibretaCore", "libreta"]
        ),
    ]
)
