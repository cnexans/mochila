package dev.mochila.sync

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select

/**
 * Where the engine waits for the peer and which control messages it accepts there (the transition table). Swift
 * twin: `SyncSessionState`, which documents the rules.
 */
enum class SyncSessionState(override val wire: String) : WireEnum {
    HELLO("hello"), STATEMENT("statement"), APPROVAL("approval"), HEADS("heads"), HISTORY("history"), PLANS("plans"),
    CAPACITY("capacity"), SERVING("serving"), FETCHING("fetching"), DONE("done");

    val accepted: Set<SyncMessageType>
        get() = when (this) {
            HELLO -> setOf(SyncMessageType.HELLO, SyncMessageType.ERROR)
            STATEMENT -> setOf(SyncMessageType.ROOTS, SyncMessageType.SUBSCRIBE, SyncMessageType.SCOPE, SyncMessageType.ERROR)
            APPROVAL -> setOf(SyncMessageType.SCOPE, SyncMessageType.ERROR)
            HEADS -> setOf(SyncMessageType.HEADS, SyncMessageType.SCOPE, SyncMessageType.ERROR)
            HISTORY -> setOf(SyncMessageType.HISTORY, SyncMessageType.WANT_HISTORY, SyncMessageType.PLAN, SyncMessageType.OBJECTS,
                SyncMessageType.PLANNED, SyncMessageType.SCOPE, SyncMessageType.ERROR)
            PLANS -> setOf(SyncMessageType.WANT_HISTORY, SyncMessageType.PLAN, SyncMessageType.OBJECTS, SyncMessageType.PLANNED,
                SyncMessageType.SCOPE, SyncMessageType.ERROR)
            CAPACITY -> setOf(SyncMessageType.CAPACITY, SyncMessageType.SCOPE, SyncMessageType.ERROR)
            SERVING -> setOf(SyncMessageType.WANT, SyncMessageType.COMMITTED, SyncMessageType.STORED, SyncMessageType.CONFLICT,
                SyncMessageType.CANCEL, SyncMessageType.SCOPE, SyncMessageType.ERROR)
            FETCHING -> setOf(SyncMessageType.DATA, SyncMessageType.END, SyncMessageType.CANCEL, SyncMessageType.SCOPE, SyncMessageType.ERROR)
            DONE -> setOf(SyncMessageType.DONE, SyncMessageType.SCOPE, SyncMessageType.ERROR)
        }

    internal val afterSelect get() = this != HELLO && this != STATEMENT && this != APPROVAL
}

internal sealed class SessionStop : Exception() {
    class Send(val code: SyncErrorCode) : SessionStop()
    class Remote(val code: SyncErrorCode) : SessionStop()
    class Transport(val reason: String) : SessionStop()
    class TimedOut : SessionStop()
    class Cancelled : SessionStop()
    class Revoked : SessionStop()
}

/** The session engine. Swift twin: `SyncSession` in Session/SessionEngine.swift, which documents each step. */
class SyncSession(
    val context: SyncSessionContext,
    internal val clock: SyncClock = SyncSystemClock(),
    internal val ids: () -> WireUuid = WireUuid::random,
) : SyncSessionEngine {
    private val cancelSignal = CompletableDeferred<Unit>()

    /** The state of every receive, in order. */
    @Volatile
    var trace: List<SyncSessionState> = emptyList()
        private set

    override suspend fun run(transport: SyncTransport): SyncSessionSummary = coroutineScope {
        // Bounded read-ahead: once MAILBOX_CAPACITY frames wait, the reader suspends until the engine takes one
        // (backpressure), so a peer cannot make this device buffer frames while it writes or waits on a decision.
        val inbox = Channel<Any>(MAILBOX_CAPACITY)
        val reader = launch {
            try {
                while (true) {
                    val f = transport.receive() ?: break
                    inbox.send(f)
                }
                inbox.send(End)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                inbox.send(e)
            }
        }
        val runner = SessionRunner(this@SyncSession, transport, inbox, cancelSignal, this)
        val summary = runner.run()
        trace = runner.trace.toList()
        transport.close()
        reader.cancel()
        summary
    }

    override fun cancel() {
        cancelSignal.complete(Unit)
    }

    internal object End

    companion object {
        /** At most this many frames are read ahead (each at most 256 KiB + 1). */
        const val MAILBOX_CAPACITY = 8
    }
}

private class Statement {
    var approved: WireUuid? = null
    var proposal: Triple<WireUuid, List<SyncMessage.SubscribeRoot>, List<SyncMessage.RootEntry>>? = null
    var active: Pair<WireUuid, List<SyncMessage.SubscribeRoot>>? = null
    var revoked: WireUuid? = null
}

private class IncomingPlan(val plan: SyncMessage.Plan, val objects: MutableList<SyncMessage.ObjectEntry>)

private class OutgoingPlan(val plan: SyncMessage.Plan, val manifest: SyncManifest, val manifestBytes: ByteArray, val objects: List<SyncMessage.ObjectEntry>)

private class PlanFailure(val code: SyncErrorCode) : Exception()

/** Rolls the apply transaction back: the applied document would fall outside the session's agreed scope. */
private class OutOfScope : Exception()

internal class SessionRunner(
    private val session: SyncSession,
    private val transport: SyncTransport,
    private val inbox: Channel<Any>,
    private val cancelSignal: CompletableDeferred<Unit>,
    private val scope: CoroutineScope,
) {
    val trace = ArrayList<SyncSessionState>()
    private val ctx get() = session.context
    private val store get() = ctx.store
    private val adapter get() = ctx.adapter
    private val config get() = ctx.configuration
    private val peer get() = transport.peerPin

    private var epoch: WireUuid? = null
    private var admission: SyncTypeAdmission? = null
    private var scopeDocs: Set<WireUuid> = emptySet()
    private var scopeRoots: List<SyncMessage.SubscribeRoot> = emptyList()
    private var peerMaxBytes = Long.MAX_VALUE
    private val myHeads = HashMap<WireUuid, SyncStoredRevision>()
    private val theirHeads = HashMap<WireUuid, SyncMessage.HeadEntry>()
    private val relation = HashMap<WireUuid, SyncRevisionRelation>()
    private val learned = HashMap<WireUuid, MutableList<SyncRevisionRecord>>()
    /** WANT_HISTORY requests awaiting an answer: rev -> doc. */
    private val outstanding = HashMap<WireUuid, WireUuid>()
    /** Revisions the peer answered as not held (ERROR(INVALID_OBJECT, rev)). */
    private val unavailable = HashSet<WireUuid>()
    private val peerPlans = ArrayList<IncomingPlan>()
    private var openPlan: IncomingPlan? = null
    private var peerPlanned = false
    /** True once select() activated a grant in this round. */
    private var activated = false
    private var inFlight: WireUuid? = null
    private val sent = LinkedHashMap<WireUuid, SyncReceiptOutcome>()
    private val received = LinkedHashMap<WireUuid, SyncReceiptOutcome>()
    private var bytesIn = 0L
    private var bytesOut = 0L
    private lateinit var staging: SyncFileStaging

    private fun event(e: SyncSessionEvent) = ctx.hooks.event(e)

    private fun summary(end: SyncSessionSummary.End) = SyncSessionSummary(end, sent.toMap(), received.toMap(), bytesIn, bytesOut)

    suspend fun run(): SyncSessionSummary = try {
        body()
        summary(SyncSessionSummary.End.Done)
    } catch (stop: SessionStop) {
        when (stop) {
            is SessionStop.Send -> {
                event(SyncSessionEvent.Error(stop.code, null))
                runCatching { send(SyncMessage.ErrorReport(stop.code, null)) }
                summary(SyncSessionSummary.End.Error(stop.code))
            }
            is SessionStop.Remote -> {
                event(SyncSessionEvent.Error(stop.code, null))
                summary(SyncSessionSummary.End.Error(stop.code))
            }
            is SessionStop.Transport -> summary(SyncSessionSummary.End.Transport(stop.reason))
            is SessionStop.TimedOut -> summary(SyncSessionSummary.End.TimedOut)
            is SessionStop.Cancelled -> {
                inFlight?.let { runCatching { send(SyncMessage.Cancel(it)) } }
                summary(SyncSessionSummary.End.Cancelled)
            }
            is SessionStop.Revoked -> summary(SyncSessionSummary.End.Cancelled)
        }
    } catch (e: SyncTransportException) {
        summary(SyncSessionSummary.End.Transport(e.message ?: "transport"))
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (e: Exception) {
        summary(SyncSessionSummary.End.Transport("local"))
    }

    // Frames

    private suspend fun send(message: SyncMessage) {
        val frame = try {
            SyncMessageCodec.frame(message)
        } catch (e: Exception) {
            throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        }
        try {
            transport.send(frame)
        } catch (e: SyncTransportException) {
            throw SessionStop.Transport(e.message ?: "closed")
        }
    }

    private suspend fun sendBinary(data: ByteArray) {
        try {
            transport.send(SyncFrame(SyncFrameKind.BINARY, data))
        } catch (e: SyncTransportException) {
            throw SessionStop.Transport(e.message ?: "closed")
        }
        bytesOut += data.size
    }

    private sealed interface Incoming {
        class Message(val message: SyncMessage) : Incoming
        class Binary(val data: ByteArray) : Incoming
    }

    private object Timeout

    private suspend fun next(): Any {
        val timer = scope.async { session.clock.sleep(config.idleTimeoutMillis); Timeout }
        try {
            return select {
                inbox.onReceive { it }
                cancelSignal.onAwait { SessionStop.Cancelled() }
                timer.onAwait { it }
            }
        } finally {
            timer.cancel()
        }
    }

    private suspend fun receive(state: SyncSessionState, binary: Boolean = false): Incoming {
        trace += state
        val bad = SessionStop.Send(SyncErrorCode.PROTOCOL)
        when (val item = next()) {
            is SyncFrame -> {
                if (item.kind == SyncFrameKind.BINARY) {
                    if (!binary) throw bad
                    bytesIn += item.bodySize
                    return Incoming.Binary(item.body)
                }
                val message = try {
                    SyncMessageCodec.decode(item.body)
                } catch (e: Exception) {
                    throw bad
                }
                if (message.type !in state.accepted) throw bad
                // Inside DATA..END only END, ERROR, CANCEL and SCOPE(revoke) may interrupt the binary frames.
                if (binary && message.type !in BINARY_INTERRUPTS) throw bad
                if (message is SyncMessage.ErrorReport && (message.code.closesSession || message.id == null)) {
                    throw SessionStop.Remote(message.code)
                }
                if (message is SyncMessage.Scope && state.afterSelect) {
                    if (message.state != SyncScopeState.REVOKE || message.epoch != epoch) throw bad
                    revokeLocally(message.epoch)
                    throw SessionStop.Revoked()
                }
                return Incoming.Message(message)
            }
            SyncSession.End -> throw SessionStop.Transport("closed")
            is SyncFrameException -> throw bad
            is SyncTransportException -> throw SessionStop.Transport(item.message ?: "receive")
            is Exception -> throw SessionStop.Transport("receive")
            Timeout -> throw SessionStop.TimedOut()
            is SessionStop -> throw item
            else -> throw bad
        }
    }

    private suspend fun message(state: SyncSessionState): SyncMessage =
        (receive(state) as? Incoming.Message)?.message ?: throw SessionStop.Send(SyncErrorCode.PROTOCOL)

    // Flow

    private suspend fun body() {
        startup()
        event(SyncSessionEvent.Phase(SyncSessionPhase.NEGOTIATE))
        negotiate()
        event(SyncSessionEvent.Phase(SyncSessionPhase.SELECT))
        val proceed = select()
        val epoch = this.epoch
        if (!proceed || epoch == null) {
            finish(epoch ?: SyncIds.NONE)
            return
        }
        // A grant that activated in this round widens what exports may show (adapters disclose only active scopes):
        // capture again so the adapter can re-export what the new scope changes before heads are compared.
        if (activated) captureLocalChanges()
        event(SyncSessionEvent.Phase(SyncSessionPhase.COMPARE))
        compare()
        event(SyncSessionEvent.Phase(SyncSessionPhase.PLAN))
        val mine = planOutgoing()
        send(SyncMessage.Planned(epoch))
        while (!peerPlanned) handlePlanning(message(SyncSessionState.PLANS))
        event(SyncSessionEvent.Phase(SyncSessionPhase.CAPACITY))
        if (capacity()) {
            event(SyncSessionEvent.Phase(SyncSessionPhase.TRANSFER))
            val queue: List<Pair<WireUuid, Boolean>> = if (transport.role == SyncRole.INITIATOR) {
                mine.map { it.plan.id to true } + peerPlans.map { it.plan.id to false }
            } else {
                peerPlans.map { it.plan.id to false } + mine.map { it.plan.id to true }
            }
            for ((id, outgoing) in queue) {
                if (outgoing) serve(mine.first { it.plan.id == id }) else fetch(peerPlans.first { it.plan.id == id })
            }
            dropStalePending()
        }
        finish(epoch)
    }

    /** After a full transfer phase: drop pending rows (and files) whose hash no plan of this round still needs. */
    private fun dropStalePending() {
        val needed = peerPlans.flatMap { p -> p.objects.map { it.hash } }.toSet()
        for (t in store.pendingTransfers(peer)) {
            if (t.hash in needed) continue
            store.removePendingTransfer(t.plan, t.hash)
            staging.remove(t.hash)
        }
    }

    private suspend fun finish(epoch: WireUuid) {
        event(SyncSessionEvent.Phase(SyncSessionPhase.FINISH))
        send(SyncMessage.Done(epoch))
        val done = message(SyncSessionState.DONE) as? SyncMessage.Done
        if (done == null || done.epoch != epoch) throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        store.recordContact(peer, session.clock.nowMillis())
    }

    private fun startup() {
        // One subdirectory per peer: a session's orphan sweep never touches another peer's open files.
        staging = SyncFileStaging(ctx.stagingDirectory.resolve(peer.value.take(16)))
        staging.removeOrphans(store.pendingTransfers(peer).map { it.hash }.toSet())
        captureLocalChanges()
    }

    /** Serialized process-wide: concurrent rounds with different peers must not each capture the same change. */
    private fun captureLocalChanges() = synchronized(CAPTURE_LOCK) { captureUnlocked() }

    private fun captureUnlocked() {
        val feed = adapter.changes(store.generationCursor())
        val author = store.installation()
        for (doc in feed.documents) capture(doc, author)
        store.setGenerationCursor(feed.generation)
    }

    /** Exports [doc] as a new head unless its content equals the current head. True when it saved one. */
    private fun capture(doc: WireUuid, author: WireUuid): Boolean {
        val head = store.heads(doc).firstOrNull()
        val exported = adapter.export(doc, session.ids(), listOfNotNull(head?.rev), author, SyncVisibility(setOf(doc)))
        val m = exported.manifest
        if (head != null) {
            val old = store.manifest(head.digest)?.let { runCatching { SyncManifestCodec.decode(it, null) }.getOrNull() }
            if (old != null && old.kind == m.kind && old.root == m.root && old.records == m.records && old.affected == m.affected &&
                old.group == m.group
            ) return false
        }
        if (head == null && m.kind == SyncHeadKind.DELETE) return false
        store.transaction {
            store.saveRevision(SyncStoredRevision(doc, m.rev, m.parents, exported.digest, m.kind, author))
            store.saveManifest(exported.manifestBytes, exported.digest)
            store.setHead(doc, m.rev)
        }
        return true
    }

    /** A new document may be received only when an agreed root could contain it (Swift twin documents it). */
    private fun couldAdmitNew(doc: WireUuid): Boolean = scopeRoots.any { it.id == doc || it.recursive }

    private suspend fun negotiate() {
        val types = adapter.supportedTypes
        send(SyncMessage.Hello(1, config.app, config.adapterVersion, config.features, types, config.maxObjectBytes))
        val hello = message(SyncSessionState.HELLO) as? SyncMessage.Hello ?: throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        val adm = runCatching { SyncTypeAdmission(config.app, types, hello.types) }.getOrNull()
        if (hello.v != 1L || hello.app != config.app || hello.adapter != config.adapterVersion || adm == null) {
            throw SessionStop.Send(SyncErrorCode.INCOMPATIBLE)
        }
        admission = adm
        peerMaxBytes = hello.maxBytes
        if (store.peer(peer) == null) throw SessionStop.Send(SyncErrorCode.UNAUTHORIZED)
    }

    // Select

    private fun <T> pages(list: List<T>): List<List<T>> = if (list.isEmpty()) listOf(emptyList()) else list.chunked(PAGE)

    companion object {
        const val PAGE = 200
        private val CAPTURE_LOCK = Any()
        private val BINARY_INTERRUPTS = setOf(SyncMessageType.END, SyncMessageType.ERROR, SyncMessageType.CANCEL, SyncMessageType.SCOPE)

        /** The peer's narrowed roots with each recursive flag capped by this device's own root of the same ID. */
        fun narrowed(theirs: List<SyncMessage.SubscribeRoot>, mine: List<SyncMessage.SubscribeRoot>): List<SyncMessage.SubscribeRoot> =
            theirs.map { r -> SyncMessage.SubscribeRoot(r.id, r.recursive && (mine.firstOrNull { it.id == r.id }?.recursive ?: true)) }

        /**
         * The bytes of a plan's objects, saturating: each entry is at most 2^53-1, so a long list of them would wrap an
         * unchecked sum negative. A saturated total never fits, so the capacity check defers the plan.
         */
        fun total(objects: List<SyncMessage.ObjectEntry>): Long =
            objects.fold(0L) { acc, o -> SyncDefaultCapacityEstimator.add(acc, o.bytes) }

        fun effective(g: SyncGrant): List<SyncMessage.SubscribeRoot> {
            val byId = HashMap<WireUuid, Boolean>()
            for (r in g.outgoing + g.incoming) byId[r.id] = (byId[r.id] ?: false) || r.recursive
            return byId.keys.sorted().map { SyncMessage.SubscribeRoot(it, byId[it]!!) }
        }
    }

    private fun entries(roots: List<SyncMessage.SubscribeRoot>): List<SyncMessage.RootEntry> {
        val all = adapter.roots()
        return roots.mapNotNull { r -> all.firstOrNull { it.id == r.id }?.let { SyncMessage.RootEntry(it.id, it.kind, it.title) } }
    }

    private suspend fun sendStatement(grants: List<SyncGrant>) {
        grants.lastOrNull { it.state == SyncGrantState.APPROVED_LOCALLY }?.let {
            send(SyncMessage.Scope(it.epoch, SyncScopeState.APPROVE))
        }
        grants.lastOrNull { it.state == SyncGrantState.PROPOSED }?.let { p ->
            val list = entries(p.outgoing)
            val ids = list.map { it.id }.toSet()
            val roots = p.outgoing.filter { it.id in ids }
            pages(list).let { ps -> ps.forEachIndexed { i, page -> send(SyncMessage.Roots(page, i == ps.size - 1)) } }
            pages(roots).let { ps -> ps.forEachIndexed { i, page -> send(SyncMessage.Subscribe(p.epoch, page, i == ps.size - 1)) } }
            send(SyncMessage.Scope(p.epoch, SyncScopeState.PROPOSE))
        }
        val a = grants.firstOrNull { it.state == SyncGrantState.ACTIVE }
        if (a != null) {
            pages(effective(a)).let { ps -> ps.forEachIndexed { i, page -> send(SyncMessage.Subscribe(a.epoch, page, i == ps.size - 1)) } }
            send(SyncMessage.Scope(a.epoch, SyncScopeState.ACTIVE))
        } else {
            send(SyncMessage.Scope(grants.lastOrNull { it.state == SyncGrantState.REVOKED }?.epoch ?: SyncIds.NONE, SyncScopeState.REVOKE))
        }
    }

    private suspend fun readStatement(): Statement {
        val st = Statement()
        val rootEntries = ArrayList<SyncMessage.RootEntry>()
        var rootsDone = false
        var sub: Pair<WireUuid, List<SyncMessage.SubscribeRoot>>? = null
        var subDone = false
        fun bad(): Nothing = throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        while (true) {
            when (val m = message(SyncSessionState.STATEMENT)) {
                is SyncMessage.Roots -> {
                    if (rootsDone || sub != null || st.proposal != null || st.active != null ||
                        rootEntries.size + m.entries.size > config.maxPeerEntries) bad()
                    rootEntries += m.entries
                    rootsDone = m.last
                }
                is SyncMessage.Subscribe -> {
                    if (subDone || (sub != null && sub.first != m.epoch) ||
                        (sub?.second?.size ?: 0) + m.roots.size > config.maxPeerEntries) bad()
                    val roots = (sub?.second ?: emptyList()) + m.roots
                    sub = m.epoch to roots
                    subDone = m.last
                    if (roots.map { it.id }.toSet().size != roots.size) bad()
                }
                is SyncMessage.Scope -> when (m.state) {
                    SyncScopeState.APPROVE -> {
                        if (st.approved != null || st.proposal != null || sub != null || rootsDone) bad()
                        st.approved = m.epoch
                    }
                    SyncScopeState.PROPOSE -> {
                        val proposed = sub
                        if (st.proposal != null || !rootsDone || !subDone || proposed == null || proposed.first != m.epoch ||
                            proposed.second.map { it.id }.toSet() != rootEntries.map { it.id }.toSet() ||
                            rootEntries.size != proposed.second.size
                        ) bad()
                        for (e in rootEntries) {
                            if (e.kind != SyncRootKind.DOCUMENT && proposed.second.firstOrNull { it.id == e.id }?.recursive != true) bad()
                        }
                        st.proposal = Triple(m.epoch, proposed.second, rootEntries.toList())
                        rootEntries.clear()
                        rootsDone = false
                        subDone = false
                        sub = null
                    }
                    SyncScopeState.ACTIVE -> {
                        val s = sub
                        if (!subDone || s == null || s.first != m.epoch) bad()
                        st.active = m.epoch to s.second
                        return st
                    }
                    SyncScopeState.REVOKE -> {
                        if (sub != null || rootsDone) bad()
                        st.revoked = m.epoch
                        return st
                    }
                }
                else -> bad()
            }
        }
    }

    private fun save(g: SyncGrant) {
        store.saveGrant(g)
        event(SyncSessionEvent.ScopeChanged(g.epoch, when (g.state) {
            SyncGrantState.ACTIVE -> SyncScopeState.ACTIVE
            SyncGrantState.REVOKED -> SyncScopeState.REVOKE
            else -> SyncScopeState.APPROVE
        }))
    }

    private fun drop(g: SyncGrant) {
        val sql = store as? SqlSyncStore
        if (sql != null) sql.deleteGrant(g.peer, g.epoch) else store.saveGrant(g.copy(state = SyncGrantState.REVOKED))
    }

    private fun revokeLocally(e: WireUuid) {
        val g = store.grants(peer).firstOrNull { it.epoch == e && it.state == SyncGrantState.ACTIVE } ?: return
        save(g.copy(state = SyncGrantState.REVOKED, updatedAtMillis = session.clock.nowMillis()))
    }

    /**
     * True when every root of [list] lies inside [other] without widening recursion: the same ID listed there with
     * recursion if [list] asks for it, or a document below one of [other]'s recursive roots (whose descendants are then
     * covered too). A peer can therefore never turn a non-recursive selection recursive by narrowing.
     */
    private fun covered(list: List<SyncMessage.SubscribeRoot>, other: List<SyncMessage.SubscribeRoot>): Boolean {
        val below = adapter.documents(other.filter { it.recursive }).toSet()
        return list.all { r ->
            val o = other.firstOrNull { it.id == r.id }
            (o != null && (o.recursive || !r.recursive)) || r.id in below
        }
    }

    private suspend fun select(): Boolean {
        val grants = store.grants(peer)
        sendStatement(grants)
        val theirs = readStatement()
        val now = session.clock.nowMillis()
        var active = grants.firstOrNull { it.state == SyncGrantState.ACTIVE }
        val pending = grants.filter { it.state == SyncGrantState.PROPOSED || it.state == SyncGrantState.APPROVED_LOCALLY }
        var proceed = false
        fun adopt(p: SyncGrant) {
            val g = p.copy(state = SyncGrantState.ACTIVE, updatedAtMillis = now)
            save(g)
            active = g
            activated = true
        }

        val t = theirs.active
        val a0 = active
        if (t != null) {
            val p = pending.lastOrNull { it.epoch == t.first }
            when {
                a0 != null && a0.epoch == t.first -> proceed = true
                p != null -> {
                    adopt(p)
                    proceed = true
                }
                a0 != null && (theirs.approved == a0.epoch || theirs.proposal?.first == a0.epoch) -> proceed = true
                a0 != null -> {
                    val mine = effective(a0)
                    val mineCovered = covered(mine, t.second)
                    val theirsCovered = covered(t.second, mine)
                    if (mineCovered && (!theirsCovered || a0.epoch < t.first)) {
                        // Keep mine; the peer adopts it.
                    } else if (theirsCovered) {
                        // Never widen: each adopted root keeps this device's recursion (a root only ever narrows).
                        adopt(SyncGrant(peer, t.first, narrowed(t.second, mine), emptyList(), SyncGrantState.ACTIVE, now))
                        (store as? SqlSyncStore)?.deleteGrant(peer, a0.epoch)
                    } else {
                        revokeLocally(a0.epoch)
                        active = null
                    }
                }
            }
        } else if (a0 != null) {
            if (theirs.approved == a0.epoch || theirs.proposal?.first == a0.epoch) {
                proceed = true
            } else {
                revokeLocally(a0.epoch)
                active = null
            }
        }

        val mine = pending.lastOrNull { it.state == SyncGrantState.PROPOSED && it.epoch != active?.epoch }
        val other = theirs.proposal?.takeIf { it.first != active?.epoch }
        var runMine = mine != null
        var runTheirs = other != null
        if (runMine && runTheirs) {
            val me = config.localPin
            if (me != null) {
                runMine = me < peer
                runTheirs = !runMine
            } else {
                runMine = false
                runTheirs = false
            }
        }
        fun bad(): Nothing = throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        if (runMine && mine != null) {
            val s = message(SyncSessionState.APPROVAL) as? SyncMessage.Scope ?: bad()
            if (s.epoch != mine.epoch) bad()
            when (s.state) {
                SyncScopeState.APPROVE -> {
                    send(SyncMessage.Scope(mine.epoch, SyncScopeState.APPROVE))
                    send(SyncMessage.Scope(mine.epoch, SyncScopeState.ACTIVE))
                    val a = message(SyncSessionState.APPROVAL) as? SyncMessage.Scope ?: bad()
                    if (a.epoch != mine.epoch || a.state != SyncScopeState.ACTIVE) bad()
                    adopt(SyncGrant(peer, mine.epoch, mine.outgoing, active?.incoming ?: mine.incoming, SyncGrantState.ACTIVE, now))
                    proceed = true
                }
                SyncScopeState.REVOKE -> {
                    drop(mine)
                    event(SyncSessionEvent.ScopeChanged(mine.epoch, SyncScopeState.REVOKE))
                }
                else -> bad()
            }
        } else if (runTheirs && other != null) {
            val (pEpoch, pRoots, pEntries) = other
            val prior = pending.lastOrNull { it.epoch == pEpoch && it.state == SyncGrantState.APPROVED_LOCALLY }
            val approved = if (prior != null && prior.incoming == pRoots) {
                true
            } else {
                ctx.hooks.decide(SyncScopeProposal(peer, pEpoch, pEntries, entries(active?.outgoing ?: emptyList()),
                    pRoots.associate { it.id to it.recursive }))
            }
            if (approved) {
                val g = SyncGrant(peer, pEpoch, active?.outgoing ?: emptyList(), pRoots, SyncGrantState.APPROVED_LOCALLY, now)
                save(g)
                send(SyncMessage.Scope(pEpoch, SyncScopeState.APPROVE))
                val s = message(SyncSessionState.APPROVAL) as? SyncMessage.Scope ?: bad()
                if (s.epoch != pEpoch) bad()
                when (s.state) {
                    SyncScopeState.APPROVE -> {
                        val a = message(SyncSessionState.APPROVAL) as? SyncMessage.Scope ?: bad()
                        if (a.epoch != pEpoch || a.state != SyncScopeState.ACTIVE) bad()
                        send(SyncMessage.Scope(pEpoch, SyncScopeState.ACTIVE))
                        adopt(g)
                        proceed = true
                    }
                    SyncScopeState.REVOKE -> drop(g)
                    else -> bad()
                }
            } else {
                prior?.let { drop(it) }
                send(SyncMessage.Scope(pEpoch, SyncScopeState.REVOKE))
            }
        }
        val agreed = active
        epoch = agreed?.epoch
        if (proceed && agreed != null) {
            scopeRoots = effective(agreed)
            scopeDocs = adapter.documents(scopeRoots).toSet()
        }
        return proceed && agreed != null
    }

    private fun epochStillActive() = store.grants(peer).any { it.state == SyncGrantState.ACTIVE && it.epoch == epoch }

    private suspend fun stopForLocalScopeChange(): Nothing {
        val e = epoch
        if (e != null && store.grants(peer).none { it.state == SyncGrantState.ACTIVE }) {
            runCatching { send(SyncMessage.Scope(e, SyncScopeState.REVOKE)) }
        }
        inFlight?.let {
            runCatching { send(SyncMessage.Cancel(it)) }
            inFlight = null
        }
        throw SessionStop.Revoked()
    }

    // Compare

    private suspend fun compare() {
        for (doc in scopeDocs) store.heads(doc).firstOrNull()?.let { myHeads[doc] = it }
        val list = myHeads.keys.sorted().map { d -> myHeads[d]!!.let { SyncMessage.HeadEntry(d, it.rev, it.kind, it.digest) } }
        pages(list).let { ps -> ps.forEachIndexed { i, page -> send(SyncMessage.Heads(page, i == ps.size - 1)) } }
        var done = false
        var count = 0
        while (!done) {
            val h = message(SyncSessionState.HEADS) as? SyncMessage.Heads ?: throw SessionStop.Send(SyncErrorCode.PROTOCOL)
            count += h.entries.size
            if (count > config.maxPeerEntries) throw SessionStop.Send(SyncErrorCode.PROTOCOL)
            for (e in h.entries) {
                if (theirHeads.containsKey(e.doc)) continue
                if (e.doc !in scopeDocs && store.heads(e.doc).isNotEmpty()) continue
                theirHeads[e.doc] = e
            }
            done = h.last
        }
        var open = myHeads.keys.filter { d -> theirHeads[d]?.let { it.rev != myHeads[d]!!.rev } ?: false }.sorted()
        for ((d, h) in myHeads) {
            if (theirHeads[d]?.rev == h.rev) {
                relation[d] = SyncRevisionRelation.Same
                store.setAcknowledgedHead(peer, d, h.rev)
            }
        }
        while (open.isNotEmpty()) {
            val requests = ArrayList<SyncMessage.WantHistory>()
            val still = ArrayList<WireUuid>()
            for (d in open) {
                val local = myHeads[d]!!
                val remote = theirHeads[d]!!
                val records = store.ancestry(d, local.rev, config.historyBudget) + store.ancestry(d, remote.rev, config.historyBudget) +
                    (learned[d] ?: emptyList())
                val r = SyncRevisionGraph.classify(local.ref, SyncRevisionRef(remote.rev, remote.digest), records, config.historyBudget)
                if (r is SyncRevisionRelation.NeedsHistory) {
                    val ask = r.missing.filter { it !in unavailable }
                    if (ask.isEmpty()) {
                        // The peer does not hold the missing ancestry: the base cannot be verified, so review.
                        relation[d] = SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.BUDGET)
                    } else {
                        requests += ask.map { SyncMessage.WantHistory(d, it) }
                        still += d
                    }
                } else {
                    relation[d] = r
                }
            }
            open = still
            if (requests.isEmpty()) break
            askHistory(requests)
        }
        fetchNewAncestry()
    }

    private suspend fun askHistory(requests: List<SyncMessage.WantHistory>) {
        for (r in requests) {
            outstanding[r.rev] = r.doc
            send(r)
        }
        while (outstanding.isNotEmpty()) handlePlanning(message(SyncSessionState.HISTORY))
    }

    /** A document new to this device arrives with its ancestry (up to the per-round bound). Swift twin documents it. */
    private suspend fun fetchNewAncestry() {
        val count = HashMap<WireUuid, Int>()
        var frontier = theirHeads.keys.sorted().filter { d -> myHeads[d] == null && store.heads(d).isEmpty() }
            .map { SyncMessage.WantHistory(it, theirHeads[it]!!.rev) }
        val asked = frontier.map { it.rev }.toHashSet()
        frontier.forEach { count[it.doc] = 1 }
        while (frontier.isNotEmpty()) {
            val before = learned.values.flatten().map { it.rev }.toHashSet()
            askHistory(frontier)
            val next = ArrayList<SyncMessage.WantHistory>()
            for (d in learned.keys.sorted()) {
                for (record in learned[d]!!) {
                    if (record.rev in before) continue
                    for (parent in record.parents) {
                        if ((count[d] ?: 0) >= config.historyBudget) continue
                        if (!asked.add(parent) || store.ancestry(d, parent, 1).isNotEmpty()) continue
                        count[d] = (count[d] ?: 0) + 1
                        next += SyncMessage.WantHistory(d, parent)
                    }
                }
            }
            frontier = next
        }
    }

    private suspend fun handlePlanning(m: SyncMessage) {
        fun bad(): Nothing = throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        when (m) {
            is SyncMessage.History -> {
                if (outstanding[m.rev] != m.doc) bad()
                outstanding.remove(m.rev)
                learned.getOrPut(m.doc) { ArrayList() } += SyncRevisionRecord(m.rev, m.parents, m.digest)
            }
            is SyncMessage.ErrorReport -> {
                // ERROR(INVALID_OBJECT, rev): the peer does not hold that revision.
                val rev = m.id
                if (m.code != SyncErrorCode.INVALID_OBJECT || rev == null || outstanding.remove(rev) == null) bad()
                unavailable += rev
            }
            is SyncMessage.WantHistory -> {
                if (m.doc !in scopeDocs) throw SessionStop.Send(SyncErrorCode.UNAUTHORIZED)
                val r = store.ancestry(m.doc, m.rev, 1).firstOrNull()
                if (r == null) {
                    // A relay may hold a document without part of its ancestry: say so instead of closing the session.
                    send(SyncMessage.ErrorReport(SyncErrorCode.INVALID_OBJECT, m.rev))
                    return
                }
                send(SyncMessage.History(m.doc, r.rev, r.parents, r.digest))
            }
            is SyncMessage.Plan -> {
                if (openPlan != null || m.epoch != epoch || m.mode != SyncPlanMode.APPLY || peerPlans.any { it.plan.id == m.id } || peerPlanned ||
                    peerPlans.size >= config.maxPeerPlans) bad()
                if (m.doc !in scopeDocs && (store.heads(m.doc).isNotEmpty() || !couldAdmitNew(m.doc))) {
                    throw SessionStop.Send(SyncErrorCode.UNAUTHORIZED)
                }
                openPlan = IncomingPlan(m, ArrayList())
            }
            is SyncMessage.Objects -> {
                val open = openPlan ?: bad()
                if (open.plan.id != m.id || open.objects.size + m.entries.size > config.maxPeerEntries) bad()
                open.objects += m.entries
                if (open.objects.map { it.hash }.toSet().size != open.objects.size) bad()
                if (m.last) {
                    peerPlans += open
                    openPlan = null
                    event(SyncSessionEvent.Planned(open.plan.id, open.plan.doc, SyncPlanDirection.INCOMING, open.plan.mode,
                        total(open.objects)))
                }
            }
            is SyncMessage.Planned -> {
                if (m.epoch != epoch || openPlan != null || peerPlanned) bad()
                peerPlanned = true
            }
            else -> bad()
        }
    }

    // Plan

    /** The adapter's plan order kept a permutation of [docs] (Swift twin `ordered(_:by:)`). */
    private fun ordered(docs: List<WireUuid>, adapter: SyncAdapter): List<WireUuid> {
        val all = docs.toSet()
        val seen = HashSet<WireUuid>()
        val first = adapter.planOrder(docs).filter { it in all && seen.add(it) }
        return first + docs.filter { it !in seen }
    }

    private suspend fun planOutgoing(): List<OutgoingPlan> {
        val epoch = this.epoch ?: return emptyList()
        val author = store.installation()
        val out = ArrayList<OutgoingPlan>()
        for (d in ordered(myHeads.keys.sorted(), adapter)) {
            val head = myHeads[d]!!
            val base = theirHeads[d]?.rev
            if (base != null) {
                val r = relation[d]
                if (r !is SyncRevisionRelation.Descendant && r !is SyncRevisionRelation.Divergent && r !is SyncRevisionRelation.UnknownBase) continue
            }
            val bytes = store.manifest(head.digest) ?: continue
            val manifest = runCatching { SyncManifestCodec.decode(bytes, null) }.getOrNull() ?: continue
            val sizes = HashMap<Sha256Hex, Long>()
            for (r in manifest.records) {
                sizes[r.hash] = r.bytes
                for (a in r.assets) sizes[a.hash] = a.bytes
            }
            sizes.remove(head.digest)
            val objects = listOf(SyncMessage.ObjectEntry(head.digest, bytes.size.toLong())) +
                sizes.keys.sorted().map { SyncMessage.ObjectEntry(it, sizes[it]!!) }
            val plan = SyncMessage.Plan(SyncIds.plan(author, d, base, head.rev, SyncPlanMode.APPLY), d, base, head.rev, epoch, head.digest,
                bytes.size.toLong(), manifest.requiredTypes, SyncPlanMode.APPLY)
            if (objects.any { it.bytes > peerMaxBytes }) {
                // The peer announced a smaller object limit: never offer it; report it locally instead.
                outcome(plan, SyncPlanDirection.OUTGOING, SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT))
                continue
            }
            out += OutgoingPlan(plan, manifest, bytes, objects)
        }
        for (p in out) {
            send(p.plan)
            pages(p.objects).let { ps -> ps.forEachIndexed { i, page -> send(SyncMessage.Objects(p.plan.id, page, i == ps.size - 1)) } }
            (store as? SqlSyncStore)?.savePlan(SyncStoredPlan(p.plan, peer, SyncPlanDirection.OUTGOING, "queued"))
            event(SyncSessionEvent.Planned(p.plan.id, p.plan.doc, SyncPlanDirection.OUTGOING, SyncPlanMode.APPLY, total(p.objects)))
        }
        return out
    }

    private fun heldBytes(hash: Sha256Hex, bytes: Long): Long {
        if (runCatching { adapter.holds(hash) }.getOrDefault(false)) return bytes
        val t = runCatching { store.pendingTransfers(peer).firstOrNull { it.hash == hash } }.getOrNull() ?: return 0
        return if (staging.stagedLength(hash) >= t.received) t.received else 0
    }

    private suspend fun capacity(): Boolean {
        val epoch = this.epoch ?: return false
        val costs = peerPlans.map { p -> SyncPlanCost(p.plan.id, p.objects, SyncApplyCost(0, 0, total(p.objects))) }
        val sizes = HashMap<Sha256Hex, Long>()
        peerPlans.forEach { p -> p.objects.forEach { sizes[it.hash] = it.bytes } }
        val local = ctx.estimator.estimate(costs, { heldBytes(it, sizes[it] ?: 0) }, ctx.freeSpace.freeBytes())
        send(local.capacity(epoch))
        val remote = message(SyncSessionState.CAPACITY) as? SyncMessage.Capacity ?: throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        if (remote.epoch != epoch) throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        event(SyncSessionEvent.Capacity(local, remote))
        return local.ready && remote.ready
    }

    // Transfer as sender

    private suspend fun serve(p: OutgoingPlan) {
        val authorized = hashSetOf(p.plan.manifestHash)
        val sizes = p.objects.associate { it.hash to it.bytes }
        fun bad(): Nothing = throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        // The offset of each hash's first WANT in this plan. Each object streams once; the only second WANT is the
        // receiver's one restart from 0 after a resumed prefix failed verification (WIRE «Planning and receipts» 2).
        val wanted = HashMap<Sha256Hex, Long>()
        val restarted = HashSet<Sha256Hex>()
        while (true) {
            when (val m = message(SyncSessionState.SERVING)) {
                is SyncMessage.Want -> {
                    val size = sizes[m.hash]
                    if (m.hash !in authorized || size == null) throw SessionStop.Send(SyncErrorCode.UNAUTHORIZED)
                    if (m.offset > size) bad()
                    val first = wanted[m.hash]
                    if (first == null) wanted[m.hash] = m.offset
                    else if (first == 0L || m.offset != 0L || !restarted.add(m.hash)) bad()
                    if (!epochStillActive()) stopForLocalScopeChange()
                    if (m.hash == p.plan.manifestHash) authorized += sizes.keys
                    send(SyncMessage.DataHeader(m.hash, m.offset, size - m.offset))
                    var offset = m.offset
                    inFlight = p.plan.id
                    while (offset < size) {
                        // A local revocation stops the object mid-stream: SCOPE(revoke), then CANCEL.
                        if (offset > m.offset && !epochStillActive()) stopForLocalScopeChange()
                        val n = minOf(SyncFrameLimits.MAX_BINARY_BODY.toLong(), size - offset).toInt()
                        val chunk = if (m.hash == p.plan.manifestHash) {
                            p.manifestBytes.copyOfRange(offset.toInt(), offset.toInt() + n)
                        } else {
                            adapter.readObject(m.hash, offset, n)
                        }
                        if (chunk.size != n) throw SessionStop.Transport("object read")
                        sendBinary(chunk)
                        offset += n
                    }
                    inFlight = null
                    send(SyncMessage.End(m.hash))
                }
                is SyncMessage.Committed -> {
                    if (m.id != p.plan.id || m.doc != p.plan.doc || m.head != p.plan.head || m.manifestHash != p.plan.manifestHash) bad()
                    store.setAcknowledgedHead(peer, p.plan.doc, p.plan.head)
                    return outcome(p.plan, SyncPlanDirection.OUTGOING, SyncReceiptOutcome.Committed)
                }
                is SyncMessage.Stored -> {
                    if (m.id != p.plan.id || m.doc != p.plan.doc || m.head != p.plan.head || m.manifestHash != p.plan.manifestHash) bad()
                    return outcome(p.plan, SyncPlanDirection.OUTGOING, SyncReceiptOutcome.Stored)
                }
                is SyncMessage.Conflict -> {
                    if (m.id != p.plan.id || p.plan.head !in m.heads) bad()
                    return outcome(p.plan, SyncPlanDirection.OUTGOING, SyncReceiptOutcome.Conflict(m.heads))
                }
                is SyncMessage.ErrorReport -> {
                    if (m.id != p.plan.id) bad()
                    return outcome(p.plan, SyncPlanDirection.OUTGOING, SyncReceiptOutcome.Rejected(m.code))
                }
                is SyncMessage.Cancel -> {
                    if (m.id != p.plan.id) bad()
                    throw SessionStop.Cancelled()
                }
                else -> bad()
            }
        }
    }

    private fun outcome(plan: SyncMessage.Plan, direction: SyncPlanDirection, o: SyncReceiptOutcome) {
        if (direction == SyncPlanDirection.OUTGOING) sent[plan.id] = o else received[plan.id] = o
        val state = when (o) {
            SyncReceiptOutcome.Committed -> "committed"
            SyncReceiptOutcome.Stored -> "stored"
            is SyncReceiptOutcome.Conflict -> "conflict"
            is SyncReceiptOutcome.Rejected -> "rejected"
        }
        runCatching { (store as? SqlSyncStore)?.savePlan(SyncStoredPlan(plan, peer, direction, state)) }
        event(SyncSessionEvent.Outcome(plan.id, plan.doc, direction, o))
    }

    // Transfer as receiver

    private suspend fun fetch(ip: IncomingPlan) {
        try {
            receivePlan(ip)
        } catch (f: PlanFailure) {
            inFlight = null
            send(SyncMessage.ErrorReport(f.code, ip.plan.id))
            event(SyncSessionEvent.Error(f.code, ip.plan.id))
            outcome(ip.plan, SyncPlanDirection.INCOMING, SyncReceiptOutcome.Rejected(f.code))
        }
    }

    private suspend fun reply(r: SyncStoredReceipt) {
        when (val o = r.outcome) {
            SyncReceiptOutcome.Committed -> send(SyncMessage.Committed(r.plan, r.doc, r.head, r.manifestHash))
            SyncReceiptOutcome.Stored -> send(SyncMessage.Stored(r.plan, r.doc, r.head, r.manifestHash))
            is SyncReceiptOutcome.Conflict -> send(SyncMessage.Conflict(r.plan, o.heads))
            is SyncReceiptOutcome.Rejected -> send(SyncMessage.ErrorReport(o.code, r.plan))
        }
        outcome(SyncMessage.Plan(r.plan, r.doc, null, r.head, epoch ?: SyncIds.NONE, r.manifestHash, 0, emptyList(), SyncPlanMode.APPLY),
            SyncPlanDirection.INCOMING, r.outcome)
    }

    private suspend fun receivePlan(ip: IncomingPlan) {
        val p = ip.plan
        store.receipt(p.id)?.let { r ->
            if (r.peer != peer || r.doc != p.doc || r.head != p.head || r.manifestHash != p.manifestHash) throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
            if (r.outcome !is SyncReceiptOutcome.Rejected) return reply(r)
        }
        val admission = this.admission ?: throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        if (admission.checkPlan(p.requiredTypes, SyncPlanDirection.INCOMING) != null) throw PlanFailure(SyncErrorCode.UNSUPPORTED_TYPE)
        // The relation was classified for the advertised head: a plan for another revision would skip that check.
        val advertised = theirHeads[p.doc]
        if (advertised == null || advertised.rev != p.head || advertised.digest != p.manifestHash) throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
        val head = store.heads(p.doc).firstOrNull()
        if (head?.rev != p.base) throw PlanFailure(SyncErrorCode.STALE_BASE)
        if (head != null && relation[p.doc] != SyncRevisionRelation.Ancestor) {
            val r = SyncStoredReceipt(peer = peer, plan = p.id, doc = p.doc, head = p.head, manifestHash = p.manifestHash,
                outcome = SyncReceiptOutcome.Conflict(listOf(head.rev, p.head)), atMillis = session.clock.nowMillis())
            store.saveReceipt(r)
            return reply(r)
        }
        val sizes = ip.objects.associate { it.hash to it.bytes }
        if (sizes[p.manifestHash] != p.bytes || p.bytes > minOf(config.maxObjectBytes, config.maxManifestBytes)) {
            throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
        }
        inFlight = p.id
        fetchObject(p, p.manifestHash, p.bytes)
        val manifestBytes = staging.data(p.manifestHash)
        val manifest = runCatching { SyncManifestCodec.decode(manifestBytes, SyncProtocolId(1, config.app, config.adapterVersion)) }.getOrNull()
        if (manifest == null || manifest.doc != p.doc || manifest.rev != p.head) throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
        if (admission.checkManifest(p.requiredTypes, manifest, SyncPlanDirection.INCOMING) != null) throw PlanFailure(SyncErrorCode.UNSUPPORTED_TYPE)
        (learned[p.doc]?.firstOrNull { it.rev == p.head } ?: store.ancestry(p.doc, p.head, 1).firstOrNull())?.let {
            if (it.parents != manifest.parents || it.digest != p.manifestHash) throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
        }
        if (head == null && p.doc !in scopeDocs && !adapter.admitsNew(manifest, scopeRoots)) throw SessionStop.Send(SyncErrorCode.UNAUTHORIZED)
        if (head != null && manifest.kind == SyncHeadKind.DELETE && !subtreeMayBeTrashed(manifest)) {
            // Concurrent work below the deleted root: hold the whole deletion; apply nothing.
            val r = SyncStoredReceipt(peer = peer, plan = p.id, doc = p.doc, head = p.head, manifestHash = p.manifestHash,
                outcome = SyncReceiptOutcome.Conflict(listOf(head.rev, p.head)), atMillis = session.clock.nowMillis())
            store.saveReceipt(r)
            inFlight = null
            return reply(r)
        }
        val closure = HashMap<Sha256Hex, Long>()
        for (r in manifest.records) {
            closure[r.hash] = r.bytes
            for (a in r.assets) closure[a.hash] = a.bytes
        }
        for ((hash, bytes) in closure) if (sizes[hash] != bytes || bytes > config.maxObjectBytes) throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
        for (hash in closure.keys.sorted()) {
            if (!adapter.holds(hash) && !staging.contains(hash)) fetchObject(p, hash, closure[hash]!!)
        }
        val staged = SyncStagedRevision(manifest, p.manifestHash, peer, staging)
        try {
            adapter.validate(staged)
        } catch (e: SyncAdapterException) {
            throw PlanFailure(e.code)
        }
        val cost = adapter.estimateApply(manifest)
        val check = ctx.estimator.estimate(listOf(SyncPlanCost(p.id, emptyList(), cost)), { 0 }, ctx.freeSpace.freeBytes())
        if (!check.ready) throw PlanFailure(SyncErrorCode.NO_SPACE)
        if (!epochStillActive()) stopForLocalScopeChange()
        val receipt = SyncStoredReceipt(p.id, peer, p.doc, p.head, p.manifestHash, SyncReceiptOutcome.Committed, session.clock.nowMillis())
        val author = store.installation()
        // RFC «Recheck authorization at commit» (Swift twin documents it): a document new to this device must lie in
        // the epoch's effective roots after the write, or nothing commits and the plan is rejected (plan-level code).
        val roots = store.grants(peer).firstOrNull { it.state == SyncGrantState.ACTIVE && it.epoch == epoch }?.let(::effective) ?: emptyList()
        val applied = try {
            synchronized(CAPTURE_LOCK) {
                store.transaction {
                    if (store.heads(p.doc).firstOrNull()?.rev != p.base) return@transaction SyncApplyOutcome.STALE_BASE
                    // Recheck the destination generation under the write lock: a local edit since capture wins.
                    if (p.doc in adapter.changes(store.generationCursor()).documents && capture(p.doc, author)) {
                        return@transaction SyncApplyOutcome.STALE_BASE
                    }
                    val o = adapter.apply(staged, p.base)
                    if (o != SyncApplyOutcome.APPLIED) return@transaction o
                    if (manifest.root != null && p.doc !in adapter.documents(roots)) throw OutOfScope()
                    learned[p.doc]?.let { store.saveHistory(p.doc, it) }
                    store.saveRevision(SyncStoredRevision(p.doc, p.head, manifest.parents, p.manifestHash, manifest.kind, manifest.author))
                    store.saveManifest(manifestBytes, p.manifestHash)
                    store.setHead(p.doc, p.head)
                    store.setAcknowledgedHead(peer, p.doc, p.head)
                    if (manifest.kind == SyncHeadKind.DELETE) {
                        // The 30-day retention counts from local receipt, by this device's clock.
                        SyncTrashLedger(store, adapter, session.clock::nowMillis).recordDeletion(p.doc, p.head, manifest.affected)
                    }
                    store.saveReceipt(receipt)
                    val done = manifest.records.flatMap { r -> listOf(r.hash) + r.assets.map { it.hash } }.toSet() + p.manifestHash
                    store.pendingTransfers(peer).filter { it.plan == p.id || it.hash in done }.forEach { store.removePendingTransfer(it.plan, it.hash) }
                    SyncApplyOutcome.APPLIED
                }
            }
        } catch (e: OutOfScope) {
            throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
        } catch (e: SyncAdapterException) {
            // The rollback already undid any partial write; reject this plan only.
            throw PlanFailure(e.code)
        }
        if (applied != SyncApplyOutcome.APPLIED) throw PlanFailure(SyncErrorCode.STALE_BASE)
        closure.keys.forEach { staging.remove(it) }
        staging.remove(p.manifestHash)
        if (manifest.kind == SyncHeadKind.DELETE) event(SyncSessionEvent.Trashed(p.doc))
        inFlight = null
        reply(receipt)
    }

    /** Swift twin `subtreeMayBeTrashed` documents the rule. */
    private fun subtreeMayBeTrashed(manifest: SyncManifest): Boolean {
        val held = hashSetOf(manifest.doc)
        for (d in manifest.affected) if (store.heads(d).isNotEmpty()) held += d
        val docs = SyncSubtreeCheck.deletedDocuments(manifest, held)
        val actions = HashMap<WireUuid, SyncReconcileAction>()
        actions[manifest.doc] = SyncReconcileAction.Trash
        for (d in docs) {
            if (d == manifest.doc) continue
            val theirs = theirHeads[d] ?: continue
            actions[d] = SyncReconciler.decide(relation[d], store.heads(d).firstOrNull()?.kind, theirs.kind, null)
        }
        return SyncSubtreeCheck.evaluate(docs, actions) is SyncSubtreeCheck.Verdict.Apply
    }

    /**
     * Fetches one authorized object into staging and verifies it while streaming (nothing is held in memory). The
     * DATA header must announce exactly the missing `size - offset` bytes, so a peer never streams more than planned.
     */
    private suspend fun fetchObject(p: SyncMessage.Plan, hash: Sha256Hex, size: Long) {
        fun bad(): Nothing = throw SessionStop.Send(SyncErrorCode.PROTOCOL)
        // Staging is keyed by hash, so a verified prefix is reused whichever plan fetched it.
        val prior = store.pendingTransfers(peer).firstOrNull { it.hash == hash && it.bytes == size }
        var offset = 0L
        if (prior != null && prior.bytes == size && staging.stagedLength(hash) >= prior.received) offset = prior.received
        for (attempt in 0 until 2) {
            if (!epochStillActive()) stopForLocalScopeChange()
            val file = staging.open(hash, offset)
            try {
                send(SyncMessage.Want(hash, offset))
                val first = (receive(SyncSessionState.FETCHING) as? Incoming.Message)?.message ?: bad()
                if (first is SyncMessage.ErrorReport && first.id == p.id) throw PlanFailure(first.code)
                if (first is SyncMessage.Cancel) throw SessionStop.Cancelled()
                if (first !is SyncMessage.DataHeader || first.hash != hash || first.offset != offset || first.length != size - offset) bad()
                var got = 0L
                var restart = false
                while (!restart) {
                    when (val item = receive(SyncSessionState.FETCHING, binary = true)) {
                        is Incoming.Binary -> {
                            if (got + item.data.size > first.length) bad()
                            file.write(item.data)
                            got += item.data.size
                            store.savePendingTransfer(SyncPendingTransfer(p.id, peer, hash, size, minOf(size, offset + got)))
                            event(SyncSessionEvent.Transferred(p.id, offset + got, size))
                        }
                        is Incoming.Message -> {
                            val m = item.message
                            if (m is SyncMessage.ErrorReport && m.id == p.id) throw PlanFailure(m.code)
                            if (m is SyncMessage.Cancel && m.id == p.id) throw SessionStop.Cancelled()
                            if (m !is SyncMessage.End || m.hash != hash || got != first.length) bad()
                            file.fd.sync()
                            if (offset + got == size && staging.digest(hash) == hash) {
                                staging.markVerified(hash)
                                return
                            }
                            staging.remove(hash)
                            store.pendingTransfers(peer).filter { it.hash == hash }.forEach { store.removePendingTransfer(it.plan, it.hash) }
                            if (offset == 0L || attempt == 1) throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
                            offset = 0
                            restart = true
                        }
                    }
                }
            } finally {
                runCatching { file.close() }
            }
        }
        throw PlanFailure(SyncErrorCode.INVALID_OBJECT)
    }
}
