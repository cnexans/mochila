import Foundation
import MochilaSyncCore
import MochilaSyncNet

// mochila-sync-peer: a fake-adapter peer for engine-level interop with the Kotlin :peer (owner: T4; `make interop`).
// Compile-only skeleton until the session engine and transport land.

let usage = """
usage: mochila-sync-peer serve --app <app> --port <n> --state <dir>
       mochila-sync-peer connect --app <app> --endpoint <host:port> --pin <sha256> --state <dir>
"""
FileHandle.standardError.write(Data((usage + "\nnot implemented yet (T4)\n").utf8))
exit(2)
