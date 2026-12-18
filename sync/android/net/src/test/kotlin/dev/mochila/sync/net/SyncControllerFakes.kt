package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncApplyCost
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncChangeFeed
import dev.mochila.sync.SyncConnector
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncFreeSpaceProvider
import dev.mochila.sync.SyncGrant
import dev.mochila.sync.SyncLifecycleSettings
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPendingTransfer
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRevisionRecord
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncSql
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStore
import dev.mochila.sync.SyncStoredReceipt
import dev.mochila.sync.SyncStoredRevision
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTransportException
import dev.mochila.sync.SyncTrashMarker
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import java.util.concurrent.atomic.AtomicInteger

// JVM fakes for SyncControllerTest: an in-memory store (only what the controller and pairing use), a two-root adapter,
// and a connector that links listeners and callers in memory (SyncMemoryTransport). No sockets anywhere.

class CountingSettings(consent: Boolean = false) : SyncLifecycleSettings {
    @Volatile var granted = consent
    @Volatile var pausedFlag = false
    override fun consent() = granted
    override fun setConsent(granted: Boolean) { this.granted = granted }
    override fun paused() = pausedFlag
    override fun setPaused(paused: Boolean) { pausedFlag = paused }
}

class TestStore : SyncStore {
    val installationId = WireUuid.random()
    @Volatile var enabled = false
    private val peerMap = LinkedHashMap<Sha256Hex, SyncPeer>()
    private val grantList = ArrayList<SyncGrant>()

    override val sql: SyncSql get() = throw UnsupportedOperationException("sql")
    override fun enable() { enabled = true }
    override fun isEnabled() = enabled
    override fun installation() = installationId
    override fun <T> transaction(body: () -> T): T = synchronized(this) { body() }
    override fun consent() = false
    override fun setConsent(granted: Boolean) = Unit
    override fun paused() = false
    override fun setPaused(paused: Boolean) = Unit

    @Synchronized override fun peer(pin: Sha256Hex) = peerMap[pin]
    @Synchronized override fun peers() = peerMap.values.toList()
    @Synchronized override fun trust(peer: SyncPeer) { peerMap[peer.pin] = peer }
    @Synchronized override fun forget(pin: Sha256Hex) { peerMap.remove(pin); grantList.removeAll { it.peer == pin } }
    override fun recordContact(pin: Sha256Hex, atMillis: Long) = Unit

    @Synchronized override fun grant(peer: Sha256Hex) = grantList.lastOrNull { it.peer == peer }
    @Synchronized override fun grants(peer: Sha256Hex) = grantList.filter { it.peer == peer }
    @Synchronized override fun saveGrant(grant: SyncGrant) {
        grantList.removeAll { it.peer == grant.peer && it.epoch == grant.epoch }
        grantList += grant
    }

    override fun heads(doc: WireUuid): List<SyncStoredRevision> = emptyList()
    override fun reviews(): List<SyncReviewRecord> = emptyList()
    override fun review(id: WireUuid): SyncReviewRecord? = null
    override fun trashMarkers(): List<SyncTrashMarker> = emptyList()

    private fun no(): Nothing = throw UnsupportedOperationException("not used by the controller tests")
    override fun saveRevision(revision: SyncStoredRevision) = no()
    override fun revision(doc: WireUuid, rev: WireUuid) = no()
    override fun ancestry(doc: WireUuid, from: WireUuid, budget: Int): List<SyncRevisionRecord> = no()
    override fun setHead(doc: WireUuid, rev: WireUuid) = no()
    override fun acknowledgedHead(peer: Sha256Hex, doc: WireUuid): WireUuid? = no()
    override fun setAcknowledgedHead(peer: Sha256Hex, doc: WireUuid, rev: WireUuid) = no()
    override fun manifest(digest: Sha256Hex): ByteArray? = no()
    override fun saveManifest(bytes: ByteArray, digest: Sha256Hex) = no()
    override fun receipt(plan: WireUuid): SyncStoredReceipt? = no()
    override fun saveReceipt(receipt: SyncStoredReceipt) = no()
    override fun logicalId(kind: String, local: String): WireUuid? = no()
    override fun localId(kind: String, logical: WireUuid): String? = no()
    override fun map(kind: String, local: String, logical: WireUuid) = no()
    override fun pendingTransfers(peer: Sha256Hex): List<SyncPendingTransfer> = no()
    override fun savePendingTransfer(transfer: SyncPendingTransfer) = no()
    override fun removePendingTransfer(plan: WireUuid, hash: Sha256Hex) = no()
    override fun saveReview(review: SyncReviewRecord) = no()
    override fun saveTrashMarker(marker: SyncTrashMarker) = no()
    override fun expireTrash(nowMillis: Long): List<WireUuid> = no()
}

class TestAdapter : SyncAdapter {
    val folder = WireUuid.random()
    val notebook = WireUuid.random()
    override val app = "libreta"
    override val adapterVersion = 1L
    override val supportedTypes = listOf("libreta.notebook.v1")
    /** Roots added to the two above (a folder that is also a document, for the device page). */
    @Volatile var extraRoots: List<SyncRoot> = emptyList()
    /** The next [failRoots] reads of [roots] throw (a read that races a round's write). */
    val failRoots = AtomicInteger()
    override fun roots(): List<SyncRoot> {
        if (failRoots.getAndUpdate { maxOf(0, it - 1) } > 0) throw IllegalStateException("busy")
        return listOf(
            SyncRoot(folder, SyncRootKind.FOLDER, "Primer cuatrimestre", null, 0),
            SyncRoot(notebook, SyncRootKind.DOCUMENT, "Física I", folder, 3_000_000),
        ) + extraRoots
    }
    override fun documents(roots: List<SyncMessage.SubscribeRoot>) = roots.map { it.id }.sorted()
    override fun title(doc: WireUuid) = roots().firstOrNull { it.id == doc }?.title
    @Volatile var generationValue = 0L
    override fun generation() = generationValue
    override fun changes(since: Long) = SyncChangeFeed(0, emptyList())
    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision =
        throw UnsupportedOperationException()
    override fun readObject(hash: Sha256Hex, offset: Long, length: Int) = ByteArray(0)
    override fun holds(hash: Sha256Hex) = false
    override fun estimateApply(manifest: SyncManifest) = SyncApplyCost.ZERO
    override fun validate(revision: SyncStagedRevision) = Unit
    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?) = SyncApplyOutcome.APPLIED
    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) = Unit
    override fun reviewPreview(review: SyncReviewRecord) = SyncReviewPreview("", "", "")
    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) = Unit
    override fun restore(doc: WireUuid) = Unit
    override fun purge(doc: WireUuid) = Unit
    val relinked = java.util.Collections.synchronizedList(mutableListOf<Pair<WireUuid, WireUuid>>())
    override fun relink(doc: WireUuid, remote: WireUuid) { relinked += doc to remote }
}

/** Listeners by port; a call checks the listener's pin and its acceptance of the caller like TLS pinning would. */
class MemoryNetwork {
    class Listener(val pin: Sha256Hex, val isAcceptable: (Sha256Hex) -> Boolean, val accept: (SyncTransport) -> Unit)

    val listeners = HashMap<Int, Listener>()
    private val nextPort = AtomicInteger(41000)

    fun connector(pin: Sha256Hex) = MemoryConnector(this, pin)
    fun port() = nextPort.incrementAndGet()
}

class MemoryConnector(private val network: MemoryNetwork, private val pin: Sha256Hex) : SyncConnector {
    val listens = AtomicInteger()
    val connects = AtomicInteger()
    val stops = AtomicInteger()
    @Volatile var port: Int? = null

    override suspend fun connect(endpoint: SyncEndpoint, pin: Sha256Hex): SyncTransport {
        connects.incrementAndGet()
        val l = synchronized(network) { network.listeners[endpoint.port] } ?: throw SyncTransportException.Failed("unreachable")
        if (l.pin != pin || !l.isAcceptable(this.pin)) throw SyncTransportException.UntrustedPeer()
        val (initiator, responder) = SyncMemoryTransport.pair(this.pin, l.pin)
        l.accept(responder)
        return initiator
    }

    /** Code (SAS) pairing: reaches whatever key listens on the port (the SAS binds both pins). */
    fun connectAny(endpoint: SyncEndpoint): SyncTransport {
        connects.incrementAndGet()
        val l = synchronized(network) { network.listeners[endpoint.port] } ?: throw SyncTransportException.Failed("unreachable")
        if (!l.isAcceptable(this.pin)) throw SyncTransportException.UntrustedPeer()
        val (initiator, responder) = SyncMemoryTransport.pair(this.pin, l.pin)
        l.accept(responder)
        return initiator
    }

    override suspend fun listen(port: Int, isAcceptable: (Sha256Hex) -> Boolean, accept: (SyncTransport) -> Unit): Int {
        listens.incrementAndGet()
        val p = if (port == 0) network.port() else port
        synchronized(network) { network.listeners[p] = MemoryNetwork.Listener(pin, isAcceptable, accept) }
        this.port = p
        return p
    }

    override fun stopListening() {
        stops.incrementAndGet()
        val p = port ?: return
        port = null
        synchronized(network) { network.listeners.remove(p) }
    }

    val isListening get() = port != null
}

class FixedFreeSpace(@Volatile var bytes: Long) : SyncFreeSpaceProvider {
    override fun freeBytes() = bytes
}
