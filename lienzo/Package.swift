// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Lienzo",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LienzoCore", targets: ["LienzoCore"]),
        .library(name: "LienzoSync", targets: ["LienzoSync"]),
        .executable(name: "lienzo", targets: ["lienzo"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        // Personal-device sync engine (docs/2026/12-15-sincronizacion-local), consumed by path.
        .package(name: "MochilaSync", path: "../sync"),
    ],
    targets: [
        .target(
            name: "LienzoCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Lienzo sync adapter: board documents, logical IDs, export/apply and trash over MochilaSyncCore (no sockets).
        .target(
            name: "LienzoSync",
            dependencies: [
                "LienzoCore",
                .product(name: "MochilaSyncCore", package: "MochilaSync"),
            ]
        ),
        .executableTarget(
            name: "lienzo",
            dependencies: [
                "LienzoCore",
                "LienzoSync",
                // `lienzo sync serve|connect`: TLS 1.3 sessions with pinned peers (never linked by LienzoCore or LienzoSync).
                .product(name: "MochilaSyncNet", package: "MochilaSync"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "LienzoCoreTests",
            dependencies: ["LienzoCore"]
        ),
        .testTarget(
            name: "LienzoSyncTests",
            dependencies: ["LienzoCore", "LienzoSync", .product(name: "MochilaSyncCore", package: "MochilaSync")]
        ),
        .testTarget(
            name: "LienzoCLITests",
            dependencies: ["LienzoCore", "lienzo"]
        ),
    ]
)
