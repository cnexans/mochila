package dev.mochila.sync

/**
 * Documents outside a pair's approved selection that documents inside it reference (PRD «First use»: a selected board
 * may contain a card for a board the pair does not keep), per [SyncAdapter.referencedOutside]. The UI marks them
 * «Fuera de la selección» with «Ampliar selección» and never fetches them silently. Filled into
 * [SyncServiceState.outOfSelection] by the controllers; twin of OutOfSelection.swift.
 */
object SyncOutOfSelection {
    /** Maps each such document to the first paired device (by pin) whose active grant leaves it out. */
    fun compute(store: SyncStore, adapter: SyncAdapter): Map<WireUuid, Sha256Hex> {
        val out = LinkedHashMap<WireUuid, Sha256Hex>()
        for (peer in store.peers().sortedBy { it.pin.value }) {
            val grant = store.grants(peer.pin).lastOrNull { it.state == SyncGrantState.ACTIVE } ?: continue
            val scope = adapter.documents(grant.outgoing + grant.incoming).toSet()
            for (id in adapter.referencedOutside(scope)) out.putIfAbsent(id, peer.pin)
        }
        return out
    }
}
