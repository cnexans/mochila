// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Lienzo",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LienzoCore", targets: ["LienzoCore"]),
        .executable(name: "lienzo", targets: ["lienzo"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "LienzoCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "lienzo",
            dependencies: [
                "LienzoCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "LienzoCoreTests",
            dependencies: ["LienzoCore"]
        ),
        .testTarget(
            name: "LienzoCLITests",
            dependencies: ["LienzoCore", "lienzo"]
        ),
    ]
)
