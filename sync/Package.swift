// swift-tools-version:5.10
import PackageDescription

// MochilaSync: the personal-device sync engine shared by Libreta and Lienzo
// (docs/2026/12-15-sincronizacion-local/RFC.md and WIRE.md). The apps consume it by path.
//
// MochilaSyncCore uses Foundation, CryptoKit and sqlite3 only and opens no sockets; network code lives in a separate target so
// that hosts which only need the codecs never link it. The Kotlin twin is android/:core (dev.mochila:sync-core).
// Both run the shared corpus in conformance/.
let package = Package(
    name: "MochilaSync",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MochilaSyncCore", targets: ["MochilaSyncCore"]),
        .library(name: "MochilaSyncNet", targets: ["MochilaSyncNet"]),
        .executable(name: "mochila-sync-peer", targets: ["mochila-sync-peer"]),
    ],
    targets: [
        .target(
            name: "MochilaSyncCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Network.framework transport, Bonjour, TLS identity and pairing. Never linked by Lecturas or the app cores.
        .target(
            name: "MochilaSyncNet",
            dependencies: ["MochilaSyncCore"]
        ),
        // Fake-adapter peer for engine-level interop with the Kotlin :peer (make interop).
        .executableTarget(
            name: "mochila-sync-peer",
            dependencies: ["MochilaSyncCore", "MochilaSyncNet"]
        ),
        .testTarget(
            name: "MochilaSyncCoreTests",
            dependencies: ["MochilaSyncCore"]
        ),
        .testTarget(
            name: "MochilaSyncNetTests",
            dependencies: ["MochilaSyncNet"]
        ),
    ]
)
