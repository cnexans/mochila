import Foundation

/// Documents outside a pair's approved selection that documents inside it reference (PRD «First use»: a selected
/// board may contain a card for a board the pair does not keep), per `SyncAdapter.referencedOutside(scope:)`. The UI
/// marks them «Fuera de la selección» with «Ampliar selección» and never fetches them silently. Filled into
/// `SyncServiceState.outOfSelection` by the controllers; Kotlin twin: `SyncOutOfSelection`.
public enum SyncOutOfSelection {
    /// Maps each such document to the first paired device (by pin) whose active grant leaves it out.
    public static func compute(store: SyncStore, adapter: SyncAdapter) throws -> [WireUUID: SHA256Hex] {
        var out: [WireUUID: SHA256Hex] = [:]
        for peer in try store.peers().sorted(by: { $0.pin < $1.pin }) {
            guard let grant = try store.grants(peer: peer.pin).last(where: { $0.state == .active }) else { continue }
            let scope = Set(try adapter.documents(in: grant.outgoing + grant.incoming))
            for id in try adapter.referencedOutside(scope: scope) where out[id] == nil { out[id] = peer.pin }
        }
        return out
    }
}
