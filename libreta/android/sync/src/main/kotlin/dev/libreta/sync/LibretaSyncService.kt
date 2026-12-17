package dev.libreta.sync

import dev.libreta.core.LibretaStore
import dev.libreta.core.folder
import dev.libreta.core.isSyncTrackingEnabled
import dev.libreta.core.notebook
import dev.libreta.core.syncGeneration
import dev.libreta.core.syncStagingDir
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncClock
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncFileFreeSpace
import dev.mochila.sync.SyncFreeSpaceProvider
import dev.mochila.sync.SyncGrant
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncScopeProposal
import dev.mochila.sync.SyncSession
import dev.mochila.sync.SyncSessionConfiguration
import dev.mochila.sync.SyncSessionContext
import dev.mochila.sync.SyncSessionEvent
import dev.mochila.sync.SyncSessionHooks
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.SyncSystemClock
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.WireUuid
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

class LibretaSyncServiceException(val code: String) : Exception(code) {
    companion object {
        const val NOT_ENABLED = "not_enabled"
        const val UNKNOWN_PEER = "unknown_peer"
    }
}

/** Session hooks (Swift `LibretaSyncHooks`): a proposal is approved only after `approve(peer)`, consumed once. */
class LibretaSyncHooks internal constructor(private val service: LibretaSyncService) : SyncSessionHooks {
    val events = CopyOnWriteArrayList<SyncSessionEvent>()
    @Volatile var onEvent: ((SyncSessionEvent) -> Unit)? = null

    override suspend fun decide(proposal: SyncScopeProposal): Boolean = service.consumeApproval(proposal.peer)

    override fun event(event: SyncSessionEvent) {
        events += event
        onEvent?.invoke(event)
    }
}

data class LibretaSyncPeerStatus(val peer: SyncPeer, val grants: List<SyncGrant>, val approvalPending: Boolean)

data class LibretaSyncStatus(
    val enabled: Boolean,
    val installation: WireUuid?,
    val generation: Long,
    val documents: Long,
    val pendingTransfers: Int,
    val peers: List<LibretaSyncPeerStatus>,
)

/**
 * The Libreta sync service (RFC delivery step 2; Swift `LibretaSyncService`): binds the library, the engine store over
 * the library's own connection, the adapter and the session engine. Transport, identity and pairing are the caller's,
 * so this module has no network code.
 */
class LibretaSyncService(
    val store: LibretaStore,
    allocator: LibretaSyncIdAllocator = LibretaSyncIdAllocator.random,
    probe: LibretaDirtyEditorProbe? = null,
) {
    val sql = LibretaSyncSql(store)
    val engine = SqlSyncStore(sql)
    val adapter = LibretaSyncAdapter(store, sql, SyncStoreIdMap(engine), allocator, probe)
    val hooks = LibretaSyncHooks(this)

    init {
        adapter.scope = { scopeDocuments() }
    }
    var freeSpace: SyncFreeSpaceProvider = SyncFileFreeSpace(store.location.root)
    var clock: SyncClock = SyncSystemClock()

    /** Private, persistent staging for incoming objects (resume survives a restart). */
    val stagingDirectory: File get() = File(store.syncStagingDir, "engine")

    val isEnabled: Boolean get() = runCatching { engine.isEnabled() && store.isSyncTrackingEnabled }.getOrDefault(false)

    /** Creates the engine and adapter tables in the library database and turns change capture on. Idempotent. */
    fun enable(installation: WireUuid? = null) {
        engine.enable(installation)
        adapter.enable()
        sql.execute(APPROVALS, emptyList())
        stagingDirectory.mkdirs()
    }

    private fun requireEnabled() {
        if (!isEnabled) throw LibretaSyncServiceException(LibretaSyncServiceException.NOT_ENABLED)
    }

    private fun requirePeer(peer: Sha256Hex) {
        if (engine.peer(peer) == null) throw LibretaSyncServiceException(LibretaSyncServiceException.UNKNOWN_PEER)
    }

    fun installation(): WireUuid = engine.installation()

    fun trust(peer: SyncPeer) {
        requireEnabled()
        engine.trust(peer)
    }

    fun peers(): List<SyncPeer> = engine.peers()

    fun forget(peer: Sha256Hex) {
        engine.forget(peer)
        sql.execute("DELETE FROM libreta_sync_approvals WHERE peer = ?", listOf(SyncSqlValue.Text(peer.value)))
    }

    fun libraryRoot() = SyncMessage.SubscribeRoot(LibretaSyncExporter.LIBRARY_ID, true)

    /**
     * Documents in the scope of any active grant with any peer, plus the library ID when one covers the whole library
     * (then root placement is visible). Export widens visibility with it. A proposed or locally approved grant
     * discloses nothing yet (PRD «App or scope unauthorized»); the engine captures again once it activates.
     * Accepted exception (REVIEW.md): one revision serves every peer, so a parent active with peer C stays visible by
     * ID in a manifest that peer B receives.
     */
    fun scopeDocuments(): Set<WireUuid> {
        val out = HashSet<WireUuid>()
        for (peer in engine.peers()) {
            for (g in engine.grants(peer.pin)) {
                if (g.state != SyncGrantState.ACTIVE) continue
                val roots = g.outgoing + g.incoming
                if (roots.any { it.id == LibretaSyncExporter.LIBRARY_ID }) out += LibretaSyncExporter.LIBRARY_ID
                out += adapter.documents(roots)
            }
        }
        return out
    }

    fun rootOfNotebook(id: String): SyncMessage.SubscribeRoot {
        val n = store.notebook(id)?.takeIf { it.deletedAt == null } ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "notebook")
        return SyncMessage.SubscribeRoot(adapter.exporter.logical(LibretaSyncKind.NOTEBOOK, n.id), false)
    }

    fun rootOfFolder(id: String): SyncMessage.SubscribeRoot {
        val f = store.folder(id)?.takeIf { it.deletedAt == null } ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "folder")
        return SyncMessage.SubscribeRoot(adapter.exporter.logical(LibretaSyncKind.FOLDER, f.id), true)
    }

    /** Proposes [roots] (this device's offer) to a trusted peer; both screens confirm it in the next session. */
    fun propose(peer: Sha256Hex, roots: List<SyncMessage.SubscribeRoot>, epoch: WireUuid = WireUuid.random()): SyncGrant {
        requireEnabled()
        requirePeer(peer)
        val grants = engine.grants(peer)
        for (g in grants) if (g.state == SyncGrantState.PROPOSED || g.state == SyncGrantState.APPROVED_LOCALLY) engine.deleteGrant(peer, g.epoch)
        val active = grants.firstOrNull { it.state == SyncGrantState.ACTIVE }
        val g = SyncGrant(peer, epoch, roots.sortedBy { it.id }, active?.incoming.orEmpty(), SyncGrantState.PROPOSED, clock.nowMillis())
        engine.saveGrant(g)
        return g
    }

    /** The user approves the next scope proposal from [peer] (the CLI's and tests' stand-in for the screen). */
    fun approve(peer: Sha256Hex) {
        requireEnabled()
        requirePeer(peer)
        sql.execute("INSERT OR IGNORE INTO libreta_sync_approvals (peer) VALUES (?)", listOf(SyncSqlValue.Text(peer.value)))
    }

    internal fun consumeApproval(peer: Sha256Hex): Boolean =
        sql.execute("DELETE FROM libreta_sync_approvals WHERE peer = ?", listOf(SyncSqlValue.Text(peer.value))) > 0

    /** Stops syncing with [peer]: the active grant becomes revoked (the peer learns it next session); proposals drop. */
    fun revoke(peer: Sha256Hex) {
        requireEnabled()
        for (g in engine.grants(peer)) {
            when (g.state) {
                SyncGrantState.ACTIVE -> engine.saveGrant(g.copy(state = SyncGrantState.REVOKED, updatedAtMillis = clock.nowMillis()))
                SyncGrantState.PROPOSED, SyncGrantState.APPROVED_LOCALLY -> engine.deleteGrant(peer, g.epoch)
                SyncGrantState.REVOKED -> {}
            }
        }
    }

    fun session(localPin: Sha256Hex, manual: Boolean = false, ids: (() -> WireUuid)? = null): SyncSession {
        val config = SyncSessionConfiguration(app = APP, adapterVersion = adapter.adapterVersion, manual = manual, localPin = localPin)
        val ctx = SyncSessionContext(config, engine, adapter, SyncDefaultCapacityEstimator(), freeSpace, hooks, stagingDirectory)
        return SyncSession(ctx, clock, ids ?: WireUuid::random)
    }

    /** Runs one session (HELLO through DONE) with the peer behind [transport]. */
    suspend fun round(transport: SyncTransport, localPin: Sha256Hex): SyncSessionSummary {
        if (!isEnabled) {
            transport.close()
            return SyncSessionSummary(SyncSessionSummary.End.Error(SyncErrorCode.UNAUTHORIZED))
        }
        return session(localPin).run(transport)
    }

    fun status(): LibretaSyncStatus {
        if (!isEnabled) return LibretaSyncStatus(false, null, 0, 0, 0, emptyList())
        val docs = sql.query("SELECT COUNT(DISTINCT doc) AS n FROM mochila_sync_heads", emptyList()).firstOrNull()?.long("n") ?: 0
        val approvals = sql.query("SELECT peer FROM libreta_sync_approvals", emptyList()).mapNotNull { it.text("peer") }.toSet()
        val peers = engine.peers().sortedBy { it.pin.value }.map {
            LibretaSyncPeerStatus(it, engine.grants(it.pin), it.pin.value in approvals)
        }
        return LibretaSyncStatus(true, engine.installation(), store.syncGeneration(), docs, engine.allPendingTransfers().size, peers)
    }

    companion object {
        const val APP = LibretaSyncExporter.APP
        internal const val APPROVALS = "CREATE TABLE IF NOT EXISTS libreta_sync_approvals (peer TEXT PRIMARY KEY NOT NULL)"
    }
}
