package dev.mochila.sync.net

import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncFakeAdapter
import dev.mochila.sync.SyncFreeSpaceProvider
import dev.mochila.sync.SyncGrant
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncIds
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncScopeProposal
import dev.mochila.sync.SyncSession
import dev.mochila.sync.SyncSessionConfiguration
import dev.mochila.sync.SyncSessionContext
import dev.mochila.sync.SyncSessionEvent
import dev.mochila.sync.SyncSessionHooks
import dev.mochila.sync.SyncSessionPhase
import dev.mochila.sync.SyncSqlConnection
import dev.mochila.sync.WireUuid
import java.io.File
import java.nio.file.Files
import java.util.Collections
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Test

/** Sessions over the real JSSE TLS transport. Swift twin: `SessionOverTLSTests`. */
class SessionOverTlsTest {
    private class PhaseHooks : SyncSessionHooks {
        val phases: MutableList<SyncSessionPhase> = Collections.synchronizedList(ArrayList())
        override suspend fun decide(proposal: SyncScopeProposal) = true
        override fun event(event: SyncSessionEvent) {
            if (event is SyncSessionEvent.Phase) phases += event.phase
        }
    }

    private class Peer(val name: String, root: File, docs: Int, notes: Int) {
        val dir: File = root.resolve(name).apply { mkdirs() }
        val sql = SyncSqlConnection.open(dir.resolve("lib.sqlite").path)
        val store = SqlSyncStore(sql).apply { enable(SyncIds.label("installation:$name")) }
        val library: WireUuid = SyncIds.label("library:$name")
        val adapter = SyncFakeAdapter(sql, library)
        val identity: SyncLocalIdentity = newIdentity()
        val hooks = PhaseHooks()

        init {
            sql.transaction {
                for (d in 0 until docs) {
                    val doc = SyncIds.label("doc:$name:$d")
                    adapter.createDoc(doc, "d$d")
                    for (n in 0 until notes) adapter.setNote(doc, SyncIds.label("note:$name:$d:$n"), "t$n")
                }
            }
        }

        fun session(): SyncSession {
            val free = object : SyncFreeSpaceProvider { override fun freeBytes() = 1L shl 40 }
            val ctx = SyncSessionContext(SyncSessionConfiguration(app = "fake", localPin = identity.pin), store, adapter,
                SyncDefaultCapacityEstimator(safetyReserveBytes = 0), free, hooks, dir.resolve("staging"))
            return SyncSession(ctx)
        }
    }

    /** Both devices hold large libraries: before the outbox both writers blocked forever in phase «plan». */
    @Test
    fun twoLargeLibrariesPlanBothWaysOverTls() = runBlocking(Dispatchers.Default) {
        val root = Files.createTempDirectory("tls-plan").toFile()
        try {
            val a = Peer("a", root, 8, 2000)
            val b = Peer("b", root, 8, 2000)
            a.store.trust(SyncPeer(b.identity.pin, SyncIds.label("installation:b"), "b", SyncPlatform.MAC, 0))
            b.store.trust(SyncPeer(a.identity.pin, SyncIds.label("installation:a"), "a", SyncPlatform.MAC, 0))
            val ra = listOf(SyncMessage.SubscribeRoot(a.library, true))
            val rb = listOf(SyncMessage.SubscribeRoot(b.library, true))
            val epoch = SyncIds.label("epoch:1")
            a.store.saveGrant(SyncGrant(b.identity.pin, epoch, ra, rb, SyncGrantState.ACTIVE, 0))
            b.store.saveGrant(SyncGrant(a.identity.pin, epoch, rb, ra, SyncGrantState.ACTIVE, 0))

            val inbox = Inbox()
            val server = SyncTlsConnector(b.identity, "127.0.0.1")
            try {
                val port = server.listen(0, { it == a.identity.pin }, { inbox.all.add(it) })
                val client = SyncTlsConnector(a.identity).connect(SyncEndpoint("127.0.0.1", port), b.identity.pin)
                val serverSide = inbox.first()
                val sa = a.session()
                val sb = b.session()
                val ta = async { sa.run(client) }
                val tb = async { sb.run(serverSide) }
                val deadline = System.currentTimeMillis() + 90_000
                fun reached() = SyncSessionPhase.TRANSFER in a.hooks.phases && SyncSessionPhase.TRANSFER in b.hooks.phases
                while (System.currentTimeMillis() < deadline && !reached()) delay(100)
                val ok = reached()
                sa.cancel()
                sb.cancel()
                client.close()
                serverSide.close()
                ta.await()
                tb.await()
                assertTrue("a=${a.hooks.phases} b=${b.hooks.phases}", ok)
            } finally {
                server.stopListening()
            }
        } finally {
            root.deleteRecursively()
        }
    }
}
