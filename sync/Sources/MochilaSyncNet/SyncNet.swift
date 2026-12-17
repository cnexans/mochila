import CryptoKit
import Foundation
import MochilaSyncCore
import Network

// MochilaSyncNet: Network.framework implementations of the MochilaSyncCore contracts (owners: T3 identity and pairing,
// T4 transport and discovery; sync/CONTRACTS.md). Lecturas and the app cores never link this target.

// SyncBonjourDiscovery lives in Discovery/SyncBonjourDiscovery.swift; the TLS transport, certificate and pairing
// types live in their own files.
