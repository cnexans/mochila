package dev.mochila.sync

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import java.io.File
import java.nio.file.Files

class RecordingHooks : SyncSessionHooks {
    @Volatile var approve = true
    val proposals = java.util.Collections.synchronizedList(ArrayList<SyncScopeProposal>())
    val events = java.util.Collections.synchronizedList(ArrayList<SyncSessionEvent>())
    @Volatile var onEvent: ((SyncSessionEvent) -> Unit)? = null

    override suspend fun decide(proposal: SyncScopeProposal): Boolean {
        proposals += proposal
        return approve
    }

    override fun event(event: SyncSessionEvent) {
        events += event
        onEvent?.invoke(event)
    }
}

class FixedFreeSpace(var bytes: Long) : SyncFreeSpaceProvider {
    override fun freeBytes() = bytes
}

/** One installation of the fake app. Swift twin: `TestPeer`. */
class TestPeer(val name: String, root: File) {
    val dir: File = root.resolve(name).apply { mkdirs() }
    val sql = SyncSqlConnection.open(dir.resolve("lib.sqlite").path)
    val store = SqlSyncStore(sql).apply { enable(SyncIds.label("installation:$name")) }
    val library = SyncIds.label("library:$name")
    val adapter = SyncFakeAdapter(sql, library)
    val pin = Sha256Hex.digest("peer:$name".toByteArray())
    val ids = SyncSequentialIds("rev:$name:")
    val hooks = RecordingHooks()
    val free = FixedFreeSpace(1L shl 40)
    var app = "fake"
    var adapterVersion = 1L
    var maxObjectBytes = 1L shl 31
    var maxManifestBytes = SyncSessionConfiguration.DEFAULT_MAX_MANIFEST_BYTES
    var maxPeerEntries = SyncSessionConfiguration.DEFAULT_MAX_PEER_ENTRIES
    var historyBudget = SyncRevisionGraph.MAX_REVISIONS_PER_ROUND
    val staging: File get() = dir.resolve("staging")

    fun session(clock: SyncClock = SyncSystemClock()): SyncSession {
        val config = SyncSessionConfiguration(
            app = app, adapterVersion = adapterVersion, maxObjectBytes = maxObjectBytes,
            maxManifestBytes = maxManifestBytes, localPin = pin, maxPeerEntries = maxPeerEntries, historyBudget = historyBudget,
        )
        val ctx = SyncSessionContext(config, store, adapter, SyncDefaultCapacityEstimator(safetyReserveBytes = 0), free, hooks, staging)
        return SyncSession(ctx, clock, ids::next)
    }

    fun trust(other: TestPeer) =
        store.trust(SyncPeer(other.pin, SyncIds.label("installation:${other.name}"), other.name, SyncPlatform.MAC, 0))

    fun activeGrant(other: TestPeer) = store.grants(other.pin).firstOrNull { it.state == SyncGrantState.ACTIVE }

    fun doc(label: String) = SyncIds.label("doc:$label")

    /** Total bytes of every staged file (complete or partial). */
    fun stagedBytes(): Long = staging.walkTopDown().filter { it.isFile }.sumOf { it.length() }
}

object Sessions {
    val EPOCH = SyncIds.label("epoch:1")

    fun tempRoot(): File = Files.createTempDirectory("mochila-session").toFile()

    fun grantAll(a: TestPeer, b: TestPeer, epoch: WireUuid = EPOCH, also: List<WireUuid> = emptyList()) {
        a.trust(b)
        b.trust(a)
        val ra = listOf(SyncMessage.SubscribeRoot(a.library, true)) + also.map { SyncMessage.SubscribeRoot(it, true) }
        val rb = listOf(SyncMessage.SubscribeRoot(b.library, true))
        a.store.saveGrant(SyncGrant(b.pin, epoch, ra, rb, SyncGrantState.ACTIVE, 0))
        b.store.saveGrant(SyncGrant(a.pin, epoch, rb, ra, SyncGrantState.ACTIVE, 0))
    }

    class Result(
        val a: SyncSessionSummary,
        val b: SyncSessionSummary,
        val aSent: List<SyncFrame>,
        val bSent: List<SyncFrame>,
        val aSession: SyncSession,
        val bSession: SyncSession,
    ) {
        private fun messages(frames: List<SyncFrame>) =
            frames.filter { it.kind == SyncFrameKind.JSON }.mapNotNull { runCatching { SyncMessageCodec.decode(it.body) }.getOrNull() }

        val aMessages get() = messages(aSent)
        val bMessages get() = messages(bSent)
        val all get() = aMessages + bMessages
    }

    suspend fun run(a: TestPeer, b: TestPeer, faultsA: SyncFaultTransport.Faults = SyncFaultTransport.Faults(),
                    faultsB: SyncFaultTransport.Faults = SyncFaultTransport.Faults(),
                    clockA: SyncClock = SyncSystemClock(), clockB: SyncClock = SyncSystemClock()): Result = coroutineScope {
        val (ta, tb) = SyncMemoryTransport.pair(a.pin, b.pin)
        val fa = SyncFaultTransport(ta, faultsA)
        val fb = SyncFaultTransport(tb, faultsB)
        val sa = a.session(clockA)
        val sb = b.session(clockB)
        val ra = async { sa.run(fa) }
        val rb = async { sb.run(fb) }
        Result(ra.await(), rb.await(), fa.log, fb.log, sa, sb)
    }
}

val SyncMessage.isMetadata get() = this !is SyncMessage.Hello && this !is SyncMessage.ErrorReport
