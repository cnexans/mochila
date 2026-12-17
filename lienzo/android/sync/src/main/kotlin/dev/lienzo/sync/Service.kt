package dev.lienzo.sync

import dev.lienzo.core.LienzoStore
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncClock
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncFileFreeSpace
import dev.mochila.sync.SyncFreeSpaceProvider
import dev.mochila.sync.SyncGrant
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlanDirection
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncScopeProposal
import dev.mochila.sync.SyncSession
import dev.mochila.sync.SyncSessionConfiguration
import dev.mochila.sync.SyncSessionContext
import dev.mochila.sync.SyncSessionEvent
import dev.mochila.sync.SyncSessionHooks
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncSystemClock
import dev.mochila.sync.WireUuid
import java.io.File
import java.util.Collections

/**
 * Glue between one Lienzo library and the shared engine (twin of Service.swift): the adapter, the `mochila_sync_*`
 * store on the library's own connection, trust, grants and one [SyncSession] per connection. Transport-agnostic.
 */
class LienzoSyncService(val store: LienzoStore) {
    val adapter = LienzoSyncAdapter(store)
    val engine = SqlSyncStore(LienzoSyncSql(store))

    init {
        adapter.scope = { scopeDocuments() }
    }

    /** Creates the adapter and engine tables (idempotent) and turns change capture on. */
    fun enable() {
        adapter.enable()
        engine.enable()
    }

    /** Private directory for staged objects of incoming plans, inside the library. */
    val stagingDirectory: File get() = File(store.location.root, ".sync/staging")

    fun library(): WireUuid = adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, LienzoSyncAdapter.LIBRARY_LOCAL_ID)

    fun logicalBoard(boardId: String): WireUuid = adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, boardId)

    fun trust(
        pin: Sha256Hex,
        name: String,
        platform: SyncPlatform = SyncPlatform.OTHER,
        installation: WireUuid = WireUuid.random(),
        atMillis: Long = System.currentTimeMillis(),
    ) = engine.trust(SyncPeer(pin, installation, name, platform, atMillis))

    /** Proposes offering [roots] to [peer]; the next session asks the peer to approve. Returns the epoch. */
    fun propose(
        peer: Sha256Hex,
        roots: List<SyncMessage.SubscribeRoot>,
        epoch: WireUuid = WireUuid.random(),
        atMillis: Long = System.currentTimeMillis(),
    ): WireUuid {
        require(engine.peer(peer) != null) { "unknown peer: pair or trust it first" }
        val incoming = engine.grants(peer).firstOrNull { it.state == SyncGrantState.ACTIVE }?.incoming ?: emptyList()
        engine.saveGrant(SyncGrant(peer, epoch, roots, incoming, SyncGrantState.PROPOSED, atMillis))
        return epoch
    }

    /** Revokes the active grant with [peer]: later edits stay local. */
    fun revoke(peer: Sha256Hex, atMillis: Long = System.currentTimeMillis()) {
        for (g in engine.grants(peer)) if (g.state == SyncGrantState.ACTIVE) {
            engine.saveGrant(g.copy(state = SyncGrantState.REVOKED, updatedAtMillis = atMillis))
        }
    }

    /** Documents in the scope of any live grant (active, proposed or approved here) with any peer. */
    fun scopeDocuments(): Set<WireUuid> {
        val out = HashSet<WireUuid>()
        for (peer in engine.peers()) for (g in engine.grants(peer.pin)) {
            if (g.state == SyncGrantState.REVOKED) continue
            val byId = LinkedHashMap<WireUuid, Boolean>()
            for (r in g.outgoing + g.incoming) byId[r.id] = (byId[r.id] ?: false) || r.recursive
            out += adapter.documents(byId.map { SyncMessage.SubscribeRoot(it.key, it.value) })
        }
        return out
    }

    fun session(
        localPin: Sha256Hex?,
        hooks: SyncSessionHooks,
        freeSpace: SyncFreeSpaceProvider? = null,
        manual: Boolean = false,
        clock: SyncClock = SyncSystemClock(),
        ids: () -> WireUuid = WireUuid::random,
    ): SyncSession {
        val config = SyncSessionConfiguration(LienzoSyncAdapter.APP_ID, adapter.adapterVersion, manual = manual, localPin = localPin)
        val context = SyncSessionContext(
            config, engine, adapter, SyncDefaultCapacityEstimator(), freeSpace ?: SyncFileFreeSpace(store.location.root), hooks,
            stagingDirectory,
        )
        return SyncSession(context, clock, ids)
    }

    companion object {
        fun endName(end: SyncSessionSummary.End): String = when (end) {
            SyncSessionSummary.End.Done -> "done"
            SyncSessionSummary.End.Cancelled -> "cancelled"
            SyncSessionSummary.End.TimedOut -> "timedOut"
            is SyncSessionSummary.End.Error -> end.code.wire
            is SyncSessionSummary.End.Transport -> "transport:${end.reason}"
        }

        fun outcomeName(o: SyncReceiptOutcome): String = when (o) {
            SyncReceiptOutcome.Committed -> "committed"
            SyncReceiptOutcome.Stored -> "stored"
            is SyncReceiptOutcome.Conflict -> "conflict"
            is SyncReceiptOutcome.Rejected -> "rejected:${o.code.wire}"
        }
    }
}

/** Session hooks for unattended runs (tests, interop): approve or refuse every proposal, keep the events. */
class LienzoSyncAutoHooks(val approve: Boolean) : SyncSessionHooks {
    private val log = Collections.synchronizedList(ArrayList<SyncSessionEvent>())

    override suspend fun decide(proposal: SyncScopeProposal): Boolean = approve

    override fun event(event: SyncSessionEvent) {
        log += event
    }

    val events: List<SyncSessionEvent> get() = synchronized(log) { log.toList() }

    fun reset() = log.clear()

    /** Receipt outcomes by document for one direction (the last one wins). */
    fun outcomes(direction: SyncPlanDirection): Map<WireUuid, SyncReceiptOutcome> =
        events.filterIsInstance<SyncSessionEvent.Outcome>().filter { it.direction == direction }.associate { it.doc to it.outcome }

    val planErrors get() = events.filterIsInstance<SyncSessionEvent.Error>().filter { it.plan != null }.map { it.code }
}
