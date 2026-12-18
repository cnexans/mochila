package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncActivity
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncCapacityEstimate
import dev.mochila.sync.SyncOutOfSelection
import dev.mochila.sync.SyncCapacitySummary
import dev.mochila.sync.SyncConnector
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncDiagnosticValue
import dev.mochila.sync.SyncDiagnostics
import dev.mochila.sync.SyncDiscoveredService
import dev.mochila.sync.SyncDiscovery
import dev.mochila.sync.SyncDiscoveryEvent
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncFreeSpaceProvider
import dev.mochila.sync.SyncGrant
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncLifecycleConfiguration
import dev.mochila.sync.SyncLifecycleController
import dev.mochila.sync.SyncLifecycleEngine
import dev.mochila.sync.SyncLifecycleEvent
import dev.mochila.sync.SyncLifecycleSettings
import dev.mochila.sync.SyncLifecycleState
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPairingDelegate
import dev.mochila.sync.SyncPairingException
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingPayload
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncProposalState
import dev.mochila.sync.SyncReviewItem
import dev.mochila.sync.SyncReviewLedger
import dev.mochila.sync.SyncScopeCoverage
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncDocumentLine
import dev.mochila.sync.SyncDisplayNames
import dev.mochila.sync.SyncDuplicates
import dev.mochila.sync.SyncRoundRunner
import dev.mochila.sync.SyncRoundTrigger
import dev.mochila.sync.SyncSasCode
import dev.mochila.sync.SyncScopeProposal
import dev.mochila.sync.SyncSelectionItem
import dev.mochila.sync.SyncService
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.SyncServiceState
import dev.mochila.sync.SyncSession
import dev.mochila.sync.SyncSessionConfiguration
import dev.mochila.sync.SyncSessionContext
import dev.mochila.sync.SyncSessionEvent
import dev.mochila.sync.SyncSessionHooks
import dev.mochila.sync.SyncSessionState
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncStore
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTrashItem
import dev.mochila.sync.SyncTrashLedger
import dev.mochila.sync.SyncUserError
import dev.mochila.sync.SyncIds
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File

/**
 * The real [SyncService] behind «Mis dispositivos» (Libreta) and «Dispositivos» (Lienzo) (RFC «Consent and lifecycle», «Connection lifecycle»). It owns the
 * consent gate: until the user turns sync on nothing below it exists — no identity key, no `mochila_sync_*` tables, no
 * listener, no NSD — so a session without consent makes zero network calls. With consent it runs one
 * [SyncLifecycleEngine] (policy, discovery, listener, rounds with backoff) and turns its events and the store into
 * [SyncServiceState]. Platform pieces (AndroidKeyStore, NsdManager, StatFs, ProcessLifecycleOwner) come in through
 * [Environment], so JVM tests run it with in-memory fakes. Its [lifecycle] is the [SyncLifecycleController] the process
 * lifecycle hooks feed: `onStop` (Background) closes the listener and every connection.
 *
 * Known limits (wave 2): a peer's proposal is approved or declined as a whole (toggling its items does not narrow
 * it); sizes of what a peer offers are unknown before its plans, so the pre-approval capacity covers free space only
 * (CAPACITY inside the round is binding); «Fuera de la selección» stays empty.
 *
 * Shared by the Libreta and Lienzo Android apps (dev.mochila:sync-net); the Apple twin is MochilaSyncNet's
 * SyncController. App-specific pieces come in through [Environment].
 */
class SyncController(
    val app: String,
    private val env: Environment,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) : SyncService {
    /** Everything platform-specific. Every factory except [settings] runs only after consent. */
    class Environment(
        val settings: SyncLifecycleSettings,
        val openStore: () -> SyncStore,
        val openAdapter: (SyncStore) -> SyncAdapter,
        /** Creates the adapter's tables and turns change capture on (idempotent; never a migration). */
        val enableAdapter: (SyncAdapter) -> Unit,
        val identity: () -> SyncLocalIdentity,
        val connector: (SyncLocalIdentity) -> SyncConnector,
        val discovery: () -> SyncDiscovery,
        val freeSpace: SyncFreeSpaceProvider,
        val stagingDirectory: () -> File,
        val deviceName: () -> String,
        /** Addresses a QR code advertises for a listener on [port] (at most four, best first). */
        val localEndpoints: (port: Int) -> List<SyncEndpoint>,
        val platform: SyncPlatform = SyncPlatform.ANDROID,
        /** 0 picks a free port; the e2e harness fixes it for emulator NAT forwarding (Debug only). */
        val listenPort: () -> Int = { 0 },
        /**
         * Test-environment substitute (Debug, e2e harness only; null in the product): where the paired device listens
         * when discovery cannot see it (emulators behind NAT have no mDNS to each other or to the host). Remembered for
         * every trusted peer, so the side that showed the QR can dial the scanner too.
         */
        val peerEndpoint: () -> SyncEndpoint? = { null },
        val diagnostics: SyncDiagnostics = SyncDiagnostics(),
        val nowMillis: () -> Long = System::currentTimeMillis,
        /** Code (SAS) pairing: opens a connection that accepts any listener key (the SAS binds both pins). */
        val codeConnect: suspend (SyncConnector, SyncEndpoint) -> SyncTransport = { c, e ->
            (c as? SyncTlsConnector)?.connectForCodePairing(e) ?: throw SyncPairingException(SyncPairingException.Code.INCOMPATIBLE)
        },
        /**
         * Code (SAS) pairing in the product UI. On, as on Apple (Carlos, 2026-12-17; REVIEW.md «Code pairing gate»
         * records the decision and the accepted residual risk). Hosts may still turn it off.
         */
        val codePairing: Boolean = true,
        /**
         * How long a round waits for this user's answer to the peer's proposal. Shorter than the session idle timer
         * (120 s): after it the round ends without declining and the proposal stays on screen; a later «Aprobar» is
         * kept as approved and reused by the next round, a later «Rechazar» declines it then.
         */
        val decisionTimeoutMillis: Long = 100_000,
        /**
         * While this device waits for the pairing responder to choose what to sync, how often it asks for a round so
         * the proposal reaches it even when the other device cannot find it (no discovery). 0 turns it off.
         */
        val awaitingRoundMillis: Long = 5_000,
        /**
         * How often the adapter's generation is compared while sync may exchange: a local durable write (any writer,
         * editors included) becomes a debounced DurableWrite round. 0 turns the watch off.
         */
        val changePollMillis: Long = 3_000,
    )

    /** What exists only after consent. */
    private class Running(
        val store: SyncStore,
        val adapter: SyncAdapter,
        val identity: SyncLocalIdentity,
        val connector: SyncConnector,
        val discovery: TeeDiscovery,
        val engine: SyncLifecycleEngine,
    )

    private val lock = Any()
    /** Bound on one machine-to-machine PAIR_* read (tests shorten it). */
    internal var pairingStepMillis = SyncPairingSession.STEP_TIMEOUT_MILLIS
    private val flow = MutableStateFlow(SyncServiceState(consent = if (env.settings.consent()) SyncConsentState.ON else SyncConsentState.OFF, paused = env.settings.paused()))
    override val state: StateFlow<SyncServiceState> = flow.asStateFlow()

    @Volatile private var running: Running? = null
    private var foreground = false
    private var networkAvailable: Boolean? = null
    private var pairing: SyncPairingState = SyncPairingState.Idle
    private var window: SyncPairingWindow? = null
    private var pairingJob: Job? = null
    private var codeAnswer: CompletableDeferred<Boolean>? = null
    /** The window whose user was asked to compare a code or approve the device: a failure after that ends it. */
    private var presented: SyncPairingWindow? = null
    /** The untrusted connection being paired while this screen shows the QR (closed on cancel or failure). */
    private var responder: SyncTransport? = null
    private val drafts = LinkedHashMap<Sha256Hex, SyncProposalState>()
    private val decisions = HashMap<Sha256Hex, Pair<SyncScopeProposal, CompletableDeferred<Boolean>>>()
    /** The peer's proposal on screen, live (a round waits in [decisions]) or parked (that round ended unanswered). */
    private val offers = HashMap<Sha256Hex, SyncScopeProposal>()
    /** Epochs the user rejected after their round ended: declined at the next proposal without asking again. */
    private val declined = HashSet<WireUuid>()
    /** The transport of each running round (closed to end a round that waits too long for the user). */
    private val transports = HashMap<Sha256Hex, SyncTransport>()
    /** Peers whose first proposal this device waits for (it was the pairing initiator). */
    private val awaiting = LinkedHashSet<Sha256Hex>()
    private var awaitingJob: Job? = null
    /** «Vincular» choices per pending proposal: the offered (remote) IDs to link on approval. */
    private val links = HashMap<Sha256Hex, Set<WireUuid>>()
    private val sessions = HashMap<Sha256Hex, SyncSession>()
    private val progress = HashMap<Sha256Hex, SyncDeviceSummary.Status>()
    private val deviceErrors = HashMap<Sha256Hex, SyncUserError>()
    private val errors = ArrayList<SyncUserError>()
    private val detached = ArrayList<dev.mochila.sync.SyncDetachedItem>()
    /** The peer's free space in MB as its last CAPACITY reported it. */
    private val remoteFree = HashMap<Sha256Hex, Long>()

    /** Whether the engine exists (consent was given in this process). Tests assert it stays false without consent. */
    val isStarted: Boolean get() = running != null

    /** The engine, for diagnostics and tests. */
    val engine: SyncLifecycleEngine? get() = running?.engine

    /** Starts the engine if the user already consented (call once at launch). */
    fun start() {
        if (env.settings.consent()) scope.launch { ensureRunning(); refresh() }
    }

    /**
     * The [SyncLifecycleController] that ProcessLifecycleOwner and ConnectivityManager feed (SyncAndroidLifecycle).
     * Events before consent are only remembered; `onStop` (Background) closes the listener and every connection.
     */
    val lifecycle: SyncLifecycleController = object : SyncLifecycleController {
        override val state: SyncLifecycleState
            get() = running?.engine?.state ?: synchronized(lock) {
                SyncLifecycleState(consent = env.settings.consent(), paused = env.settings.paused(), foreground = foreground)
            }

        override val activity: Set<SyncActivity> get() = running?.engine?.activity ?: emptySet()

        override fun handle(event: SyncLifecycleEvent) {
            synchronized(lock) {
                when (event) {
                    SyncLifecycleEvent.Foreground -> foreground = true
                    SyncLifecycleEvent.Background -> foreground = false
                    is SyncLifecycleEvent.NetworkChanged -> networkAvailable = event.available
                    else -> {}
                }
            }
            // Like Apple's setActive(false): pairing never outlives the foreground (no window, job or responder).
            if (event == SyncLifecycleEvent.Background) cancelPairing()
            running?.engine?.handle(event)
        }

        override fun setConsent(granted: Boolean) {
            scope.launch { perform(SyncServiceAction.SetEnabled(granted)) }
        }

        override fun setPaused(paused: Boolean) {
            scope.launch { perform(SyncServiceAction.SetPaused(paused)) }
        }
    }

    // SyncService

    override suspend fun perform(action: SyncServiceAction) {
        withContext(Dispatchers.IO) {
            try {
                act(action)
            } catch (e: Exception) {
                env.diagnostics.record("action", "error" to dev.mochila.sync.SyncDiagnosticValue.Code("failed"))
                addError(SyncUserError(code = SyncUserError.Code.TRANSFER_FAILED))
            }
            refresh()
        }
    }

    private suspend fun act(action: SyncServiceAction) {
        when (action) {
            is SyncServiceAction.SetEnabled -> {
                env.settings.setConsent(action.enabled)
                if (action.enabled) {
                    ensureRunning().engine.setConsent(true)
                } else {
                    cancelPairing()
                    running?.engine?.setConsent(false)
                }
            }
            is SyncServiceAction.SetPaused -> {
                env.settings.setPaused(action.paused)
                running?.engine?.setPaused(action.paused)
            }
            is SyncServiceAction.SyncNow -> running?.engine?.handle(SyncLifecycleEvent.ManualSync(action.peer))
            is SyncServiceAction.StartPairing -> startPairing(action.method)
            is SyncServiceAction.ConfirmCode -> codeAnswer?.complete(action.matches)
            SyncServiceAction.CancelPairing -> cancelPairing()
            is SyncServiceAction.ToggleSelection -> synchronized(lock) {
                // A proposal from the peer is approved or rejected as a whole: only this device's drafts change.
                val p = drafts[action.peer] ?: return@synchronized selectionRefused(action.peer, if (action.peer in offers) "peerProposal" else "noDraft")
                fun flip(items: List<SyncSelectionItem>) = items.map { if (it.id == action.item) it.copy(selected = !it.selected) else it }
                drafts[action.peer] = withCapacity(if (action.incoming) p.copy(incoming = flip(p.incoming)) else p.copy(outgoing = flip(p.outgoing)))
            }
            is SyncServiceAction.ApproveSelection -> approve(action.peer)
            is SyncServiceAction.CancelSelection -> reject(action.peer)
            is SyncServiceAction.EditSelection -> {
                val r = running ?: return
                // The peer's proposal on screen is answered first («Aprobar» / «Rechazar»).
                if (synchronized(lock) { action.peer in offers }) return selectionRefused(action.peer, "peerProposal")
                // A read that fails while a round writes (fix round 3: a new root's mapping raced the round) is tried
                // again once; a second failure names its cause in diagnostics and asks to try again, never «La
                // sincronización se interrumpió», which is about transfers.
                val draft = runCatching { draft(r, action.peer) }.recoverCatching { delay(200); draft(r, action.peer) }
                    .getOrElse { e ->
                        selectionRefused(action.peer, e::class.simpleName ?: "error")
                        addError(SyncUserError(code = SyncUserError.Code.TRANSFER_FAILED, peer = action.peer, message = SELECTION_FAILED))
                        return
                    } ?: return selectionRefused(action.peer, "unknownPeer")
                // «Elegir desde este dispositivo»: the user stops waiting and proposes from here (concurrent proposals
                // are serialized by the lower pin).
                synchronized(lock) {
                    awaiting.remove(action.peer)
                    if (action.peer !in drafts) drafts[action.peer] = draft
                }
                updateAwaitingRounds()
            }
            is SyncServiceAction.RevokeAll -> {
                val r = running ?: return
                r.store.transaction {
                    r.store.grants(action.peer).filter { it.state != SyncGrantState.REVOKED }.forEach {
                        r.store.saveGrant(it.copy(state = SyncGrantState.REVOKED, updatedAtMillis = env.nowMillis()))
                    }
                }
                synchronized(lock) { sessions[action.peer] }?.cancel()
                // The revoke round tells the peer now, but never lifts a pause: while paused it waits for the next round.
                if (!r.engine.state.paused) r.engine.handle(SyncLifecycleEvent.ManualSync(action.peer))
            }
            is SyncServiceAction.Forget -> {
                val r = running ?: return
                synchronized(lock) { sessions[action.peer] }?.cancel()
                (r.connector as? SyncTlsConnector)?.disconnect(action.peer)
                r.store.forget(action.peer)
                synchronized(lock) {
                    drafts.remove(action.peer)
                    offers.remove(action.peer)
                    awaiting.remove(action.peer)
                    decisions.remove(action.peer)?.second?.complete(false)
                    progress.remove(action.peer)
                    deviceErrors.remove(action.peer)
                }
            }
            is SyncServiceAction.ResolveReview -> {
                val r = running ?: return
                val review = r.store.review(action.id) ?: return
                SyncReviewLedger(r.store, r.adapter, env.nowMillis).resolve(action.id, action.choice, SyncVisibility(setOf(review.doc)))
                r.engine.handle(SyncLifecycleEvent.DurableWrite)
            }
            is SyncServiceAction.Restore -> {
                val r = running ?: return
                val ledger = SyncTrashLedger(r.store, r.adapter, env.nowMillis)
                try {
                    ledger.restore(action.doc, SyncVisibility(setOf(action.doc)))
                } catch (e: SyncAdapterException) {
                    if (e.code != SyncErrorCode.INVALID_OBJECT || e.path != RESTORE_GONE_PATH) throw e
                    // The adapter no longer holds the document (deleted for good here before the sync retention ended):
                    // nothing can come back, so its row goes and the notice says why (review fix 3; Swift twin).
                    val title = state.value.trash.firstOrNull { it.doc == action.doc }?.title ?: "El documento"
                    ledger.marker(action.doc)?.let { r.store.saveTrashMarker(it.copy(restorable = false)) }
                    addError(SyncUserError(code = SyncUserError.Code.TRANSFER_FAILED, message = goneMessage(title)))
                    return
                }
                r.engine.handle(SyncLifecycleEvent.DurableWrite)
            }
            is SyncServiceAction.DismissError -> synchronized(lock) {
                errors.removeAll { it.id == action.id }
                detached.removeAll { it.id == action.id }
                deviceErrors.entries.removeAll { it.value.id == action.id }
            }
            is SyncServiceAction.CancelSync -> synchronized(lock) { sessions[action.peer] }?.cancel()
            is SyncServiceAction.SetDuplicateLink -> synchronized(lock) {
                val now = links[action.peer] ?: emptySet()
                links[action.peer] = if (action.link) now + action.remote else now - action.remote
                drafts[action.peer]?.let { drafts[action.peer] = it.copy(linked = links[action.peer]!!) }
            }
        }
    }

    /** Creates the store tables, the adapter's capture, the identity key and the engine: only ever after consent. */
    private fun ensureRunning(): Running {
        running?.let { return it }
        synchronized(lock) {
            running?.let { return it }
            val store = env.openStore()
            store.enable()
            val adapter = env.openAdapter(store)
            env.enableAdapter(adapter)
            val identity = env.identity()
            val connector = env.connector(identity)
            val discovery = TeeDiscovery(env.discovery())
            lateinit var r: Running
            val engine = SyncLifecycleEngine(
                SyncLifecycleConfiguration(app, listenPort = env.listenPort()),
                identity.pin, env.settings, { store.peers().map { it.pin } }, discovery, connector,
                SyncRoundRunner { peer, transport, trigger -> round(r, peer, transport, trigger) },
                diagnostics = env.diagnostics, scope = scope,
            )
            r = Running(store, adapter, identity, connector, discovery, engine)
            env.peerEndpoint()?.let { e -> store.peers().forEach { engine.remember(e, it.pin) } }
            engine.onUntrustedConnection = { transport -> respond(r, transport) }
            engine.onChange = { _, _ -> scope.launch { refresh() } }
            running = r
            networkAvailable?.let { engine.handle(SyncLifecycleEvent.NetworkChanged(it)) }
            if (foreground) engine.handle(SyncLifecycleEvent.Foreground)
            if (env.changePollMillis > 0) scope.launch { watchGeneration(r) }
            scope.launch {
                while (true) {
                    maintainTrash(r)
                    delay(24L * 60 * 60 * 1000)
                }
            }
            return r
        }
    }

    /**
     * PRD/RFC 30-day retention: purges the payloads of synchronized deletions whose retention ended (never while a review
     * pins the document; markers stay, no longer restorable). Runs on the IO scope at start and daily (Swift twin).
     */
    internal fun maintainTrash() {
        running?.let { maintainTrash(it) }
    }

    private fun maintainTrash(r: Running) {
        runCatching {
            val pinned = SyncReviewLedger(r.store, r.adapter, env.nowMillis).pinnedDocuments()
            SyncTrashLedger(r.store, r.adapter, env.nowMillis).maintenance(pinned)
        }
        refresh()
    }

    /** Turns local writes into DurableWrite while exchange is allowed; one cheap query per tick. */
    private suspend fun watchGeneration(r: Running) {
        var last = runCatching { r.adapter.generation() }.getOrNull()
        while (true) {
            delay(env.changePollMillis)
            if (dev.mochila.sync.SyncActivity.EXCHANGE !in r.engine.activity) continue
            val now = runCatching { r.adapter.generation() }.getOrNull() ?: continue
            if (now != last) {
                last = now
                r.engine.handle(SyncLifecycleEvent.DurableWrite)
                // An open «Qué sincronizar» draft takes the roots that write created.
                if (synchronized(lock) { drafts.isNotEmpty() }) refresh()
            }
        }
    }

    // Rounds

    private suspend fun round(r: Running, peer: Sha256Hex, transport: SyncTransport, trigger: SyncRoundTrigger) {
        val session = SyncSession(
            SyncSessionContext(
                SyncSessionConfiguration(app, adapterVersion = r.adapter.adapterVersion, manual = trigger == SyncRoundTrigger.MANUAL, localPin = r.identity.pin),
                r.store, r.adapter, SyncDefaultCapacityEstimator(), env.freeSpace, hooks(peer), env.stagingDirectory().apply { mkdirs() },
            ),
        )
        synchronized(lock) {
            sessions[peer] = session
            transports[peer] = transport
            progress[peer] = SyncDeviceSummary.Status.Syncing(0, 0)
            deviceErrors.remove(peer)
        }
        refresh()
        val summary = try {
            session.run(transport)
        } finally {
            synchronized(lock) {
                sessions.remove(peer)
                if (transports[peer] === transport) transports.remove(peer)
                progress.remove(peer)
            }
        }
        // `sync session peer=… end=… sent=n received=n bytesIn=n bytesOut=n [state=…]`: the session's document (binary)
        // bytes, which the e2e harness reads to check that a repeat moves nothing; a session that did not end done also
        // names the protocol state it stopped in (a code, never an ID), so a failing pair can be diagnosed (Swift twin).
        env.diagnostics.record("session", *sessionFields(peer, summary, session.trace.lastOrNull()).toTypedArray())
        val failure = userError(summary.end, peer)
        synchronized(lock) { if (failure != null) deviceErrors[peer] = failure }
        refresh()
        // A cancelled round (the user's «Cancelar», the peer's CANCEL or a revocation) is no failure to retry with
        // backoff: its changes wait for the next trigger (review round 3).
        if (summary.end != SyncSessionSummary.End.Done && summary.end != SyncSessionSummary.End.Cancelled) {
            throw IllegalStateException("round ended: ${summary.end::class.simpleName}")
        }
    }


    private fun userError(end: SyncSessionSummary.End, peer: Sha256Hex): SyncUserError? = when (end) {
        SyncSessionSummary.End.Done, SyncSessionSummary.End.Cancelled -> null
        SyncSessionSummary.End.TimedOut, is SyncSessionSummary.End.Transport -> SyncUserError(code = SyncUserError.Code.TRANSFER_FAILED, peer = peer)
        is SyncSessionSummary.End.Error -> SyncUserError(code = errorCode(end.code), peer = peer)
    }

    private fun errorCode(code: SyncErrorCode) = when (code) {
        SyncErrorCode.INCOMPATIBLE -> SyncUserError.Code.INCOMPATIBLE_VERSION
        SyncErrorCode.UNAUTHORIZED -> SyncUserError.Code.ACCESS_REVOKED
        SyncErrorCode.UNSUPPORTED_TYPE -> SyncUserError.Code.UNSUPPORTED_TYPE
        SyncErrorCode.NO_SPACE -> SyncUserError.Code.NO_SPACE
        SyncErrorCode.STALE_BASE, SyncErrorCode.INVALID_OBJECT, SyncErrorCode.PROTOCOL -> SyncUserError.Code.TRANSFER_FAILED
    }

    internal fun hooks(peer: Sha256Hex) = object : SyncSessionHooks {
        override suspend fun decide(proposal: SyncScopeProposal): Boolean {
            val answer = CompletableDeferred<Boolean>()
            // The engine already rejects a kind that differs from the local root (PROTOCOL); never offer one either.
            val local = runCatching { running?.adapter?.roots() }.getOrNull().orEmpty()
            if (incomingItems(proposal.incoming, local) == null) return false
            synchronized(lock) {
                if (proposal.epoch in declined) return false
                decisions.put(peer, proposal to answer)?.second?.complete(false)
                offers[peer] = proposal
                awaiting.remove(peer)
                drafts.remove(peer)
            }
            updateAwaitingRounds()
            refresh()
            val approved = withTimeoutOrNull(env.decisionTimeoutMillis) { answer.await() }
            if (approved == null) {
                // Before the session's idle timer fires, end the round without declining: the proposal stays on
                // screen (parked in offers) and the user's later answer is kept for the next round. Closing first:
                // the round's «no» can no longer reach the peer, so nothing is declined.
                env.diagnostics.record("decision", "peer" to SyncDiagnosticValue.Peer(peer), "parked" to SyncDiagnosticValue.Flag(true))
                synchronized(lock) { transports[peer] }?.close()
            }
            synchronized(lock) { if (decisions[peer]?.second === answer) decisions.remove(peer) }
            refresh()
            return approved ?: false
        }

        override fun event(event: SyncSessionEvent) {
            when (event) {
                is SyncSessionEvent.Transferred -> synchronized(lock) { progress[peer] = SyncDeviceSummary.Status.Syncing(event.bytes, event.of) }
                is SyncSessionEvent.Capacity -> {
                    // A round that cannot transfer for lack of space says so on both devices instead of staying pending.
                    val name = running?.let { r -> runCatching { r.store.peer(peer)?.name }.getOrNull() } ?: "el otro dispositivo"
                    val e = when {
                        !event.local.ready -> SyncUserError(code = SyncUserError.Code.NO_SPACE, peer = peer)
                        !event.remote.ready -> SyncUserError(
                            code = SyncUserError.Code.NO_SPACE, peer = peer,
                            message = "Sin espacio en $name. Reducí la selección o liberá espacio en $name.",
                        )
                        else -> null
                    }
                    synchronized(lock) {
                        remoteFree[peer] = event.remote.freeMB
                        if (e != null) deviceErrors[peer] = e
                    }
                    if (e == null) return
                }
                is SyncSessionEvent.Error -> {
                    val e = SyncUserError(code = errorCode(event.code), peer = peer)
                    synchronized(lock) { deviceErrors[peer] = e }
                }
                is SyncSessionEvent.ScopeChanged -> {
                    if (event.state != dev.mochila.sync.SyncScopeState.REVOKE) return
                    // Only the peer's statement revokes inside a round (a local «Quitar acceso» writes the store
                    // directly): say so instead of silently falling back to «Elegí contenido». A dropped proposal has
                    // no row left.
                    val name = flow.value.devices.firstOrNull { it.pin == peer }?.name ?: "El otro dispositivo"
                    val revoked = running?.let { r -> runCatching { r.store.grants(peer).any { it.epoch == event.epoch && it.state == SyncGrantState.REVOKED } }.getOrNull() } == true
                    val message = if (revoked) remoteRevoked(name) else remoteDeclined(name)
                    synchronized(lock) {
                        errors.removeAll { it.code == SyncUserError.Code.ACCESS_REVOKED && it.peer == null }
                        errors += SyncUserError(code = SyncUserError.Code.ACCESS_REVOKED, message = message)
                    }
                }
                is SyncSessionEvent.Outcome -> {
                    val r = running ?: return
                    val rejected = (event.outcome as? dev.mochila.sync.SyncReceiptOutcome.Rejected)?.code
                    if (rejected == SyncErrorCode.UNSUPPORTED_TYPE || rejected == SyncErrorCode.NO_SPACE) {
                        // A plan refused per document: the round still ends DONE, so the device would otherwise read
                        // «Al día» while that document stays blocked. Name it (PRD «Compatibility»); the next round
                        // clears it at its start and reports it again while it stays blocked (Swift twin).
                        val title = runCatching { r.adapter.title(event.doc) }.getOrNull()
                        val message = if (rejected == SyncErrorCode.NO_SPACE && event.direction == dev.mochila.sync.SyncPlanDirection.OUTGOING) {
                            val name = runCatching { r.store.peer(peer)?.name }.getOrNull() ?: "el otro dispositivo"
                            "Sin espacio en $name. Reducí la selección o liberá espacio en $name."
                        } else errorCode(rejected).defaultMessage
                        val e = SyncUserError(code = errorCode(rejected), peer = peer, message = message, document = title)
                        synchronized(lock) { deviceErrors[peer] = e }
                        scope.launch { refresh() }
                        return
                    }
                    // A scope exit: the document left the pair's selection on the other device; the copy stays, detached.
                    if (event.direction != dev.mochila.sync.SyncPlanDirection.INCOMING || event.outcome != dev.mochila.sync.SyncReceiptOutcome.Committed) return
                    if (runCatching { r.store.heads(event.doc).firstOrNull()?.kind }.getOrNull() != dev.mochila.sync.SyncHeadKind.EXIT) return
                    val name = runCatching { r.store.peer(peer)?.name }.getOrNull() ?: "Otro dispositivo"
                    val title = runCatching { r.adapter.title(event.doc) }.getOrNull() ?: "Documento"
                    synchronized(lock) {
                        if (detached.none { it.doc == event.doc }) detached += dev.mochila.sync.SyncDetachedItem(WireUuid.random(), event.doc, title, name)
                    }
                }
                // «Revisar versiones»: a divergent round stored the peer's branch; the snapshot reads the ledger.
                is SyncSessionEvent.ReviewOpened -> Unit
                else -> return
            }
            scope.launch { refresh() }
        }
    }

    // Pairing (RFC «Connection lifecycle» 3; WIRE.md «Pairing»)

    private val delegate = object : SyncPairingDelegate {
        override suspend fun confirm(code: SyncSasCode, peerName: String): Boolean {
            val answer = CompletableDeferred<Boolean>()
            synchronized(lock) {
                codeAnswer = answer
                presented = window
                pairing = SyncPairingState.ComparingCode(code, peerName)
            }
            refresh()
            return answer.await()
        }

        override suspend fun approve(peerName: String, platform: SyncPlatform): Boolean {
            // Each screen asks its user to approve the other device (RFC «Connection lifecycle» 3): showing or scanning
            // the QR is not an approval. Cancelling, failing or the pairing deadline answers no.
            val answer = CompletableDeferred<Boolean>()
            synchronized(lock) {
                codeAnswer = answer
                presented = window
                pairing = SyncPairingState.ApprovingPeer(peerName, platform)
            }
            refresh()
            val approved = answer.await()
            if (approved) synchronized(lock) { if (codeAnswer === answer || codeAnswer == null) pairing = SyncPairingState.AwaitingPeer(peerName) }
            refresh()
            return approved
        }
    }

    private suspend fun startPairing(method: SyncPairingMethod) {
        if (!env.settings.consent()) return
        val r = ensureRunning()
        cancelPairing()
        if (method == SyncPairingMethod.Code && !env.codePairing) {
            // A host that turns code (SAS) pairing off (REVIEW.md «Code pairing gate»); QR pairing covers every pair.
            return fail(SyncUserError.Code.PAIRING_REJECTED)
        }
        when (method) {
            SyncPairingMethod.ShowQr, SyncPairingMethod.Code -> {
                val w = SyncPairingWindow(app, allowsCode = method == SyncPairingMethod.Code && env.codePairing, nowMillis = env.nowMillis)
                synchronized(lock) {
                    window = w
                    pairing = SyncPairingState.Connecting(null)
                }
                r.engine.setPairing(true)
                refresh()
                pairingJob = scope.launch {
                    val port = waitForPort(r) ?: return@launch fail(SyncUserError.Code.PEER_NOT_FOUND)
                    if (method == SyncPairingMethod.ShowQr) {
                        val endpoints = env.localEndpoints(port).filter { SyncPairingUri.isLocal(it.host) }.take(SyncPairingUri.MAX_ENDPOINTS)
                        if (endpoints.isEmpty()) return@launch fail(SyncUserError.Code.NETWORK_ISOLATED)
                        val payload = SyncPairingPayload(
                            app = app, endpoint = endpoints[0], pin = r.identity.pin, challenge = w.challenge,
                            alternateEndpoints = endpoints.drop(1), expiresMillis = w.expiresMillis,
                        )
                        synchronized(lock) { if (window === w) pairing = SyncPairingState.ShowingQr(SyncPairingUri.encode(payload), w.expiresMillis) }
                        refresh()
                    } else {
                        codeInitiator(r, w)
                    }
                    delay((w.expiresMillis - env.nowMillis()).coerceAtLeast(0))
                    synchronized(lock) { window === w && pairing !is SyncPairingState.Paired }.let { if (it) fail(SyncUserError.Code.PAIRING_EXPIRED) }
                }
            }
            is SyncPairingMethod.ScannedQr -> {
                // The scanning side dials out to the QR's pinned key: no pairing window, so no untrusted listener.
                synchronized(lock) { pairing = SyncPairingState.Connecting(null) }
                refresh()
                pairingJob = scope.launch {
                    val p = method.payload
                    if (p.pin == r.identity.pin) return@launch fail(SyncUserError.Code.PAIRING_REJECTED, SELF_PAIRING)
                    if (p.expiresMillis?.let { env.nowMillis() >= it } == true) return@launch fail(SyncUserError.Code.PAIRING_EXPIRED)
                    val deadline = minOf(p.expiresMillis ?: Long.MAX_VALUE, env.nowMillis() + SyncPairingWindow.DURATION_MILLIS)
                    // A peer that stalls mid-exchange fails one attempt after the pairing step timeout (review round 3:
                    // a scanner once stayed on «Conectando…» for two minutes); the scanner dials again while the QR is
                    // valid, at most SCAN_ATTEMPTS times, then says the other device stopped answering.
                    for (attempt in 1..SCAN_ATTEMPTS) {
                        var transport: SyncTransport? = null
                        var used: SyncEndpoint? = null
                        for (e in listOf(p.endpoint) + p.alternateEndpoints) {
                            transport = runCatching { r.connector.connect(e, p.pin) }.getOrNull()
                            if (transport != null) { used = e; break }
                        }
                        if (transport == null || used == null) return@launch fail(SyncUserError.Code.PEER_NOT_FOUND)
                        // The whole exchange ends at the deadline: a peer that stalls never keeps this screen pairing.
                        val done = withTimeoutOrNull((deadline - env.nowMillis()).coerceAtLeast(0)) {
                            pair(r, transport, method, used, deadline, retryStalled = attempt < SCAN_ATTEMPTS)
                        }
                        when (done) {
                            null -> {
                                transport.close()
                                return@launch fail(SyncUserError.Code.PAIRING_EXPIRED)
                            }
                            true -> return@launch
                            false -> if (env.nowMillis() >= deadline) return@launch fail(SyncUserError.Code.PAIRING_EXPIRED)
                        }
                    }
                }
            }
        }
    }

    private suspend fun waitForPort(r: Running): Int? {
        repeat(100) {
            r.engine.listeningPort?.let { return it }
            delay(50)
        }
        return null
    }

    /** Code pairing on both screens: connect to unknown services; the lower pin initiates, the other waits for it. */
    private suspend fun codeInitiator(r: Running, w: SyncPairingWindow) {
        val tried = HashSet<SyncEndpoint>()
        // A device that refused the connection may open its code screen later (the users rarely tap at the same
        // moment): try it again, at most once a second, until the window closes.
        val retryAt = HashMap<SyncEndpoint, Long>()
        val trusted = { pin: Sha256Hex -> r.store.peer(pin) != null }
        while (synchronized(lock) { window === w } && w.isOpen) {
            for (s in r.discovery.services()) {
                if (s.endpoint in tried || (retryAt[s.endpoint] ?: 0) > env.nowMillis()) continue
                val t = runCatching { env.codeConnect(r.connector, s.endpoint) }.getOrNull()
                if (t == null) {
                    retryAt[s.endpoint] = env.nowMillis() + CODE_RETRY_MILLIS
                    continue
                }
                tried.add(s.endpoint)
                if (t.peerPin == r.identity.pin || trusted(t.peerPin) || r.identity.pin > t.peerPin) {
                    t.close()
                    continue
                }
                // Bounded by the window: a responder that stalls never keeps this screen pairing.
                val done = withTimeoutOrNull((w.expiresMillis - env.nowMillis()).coerceAtLeast(0)) {
                    pair(r, t, SyncPairingMethod.Code, s.endpoint, w.expiresMillis)
                    true
                }
                if (done == null) {
                    t.close()
                    fail(SyncUserError.Code.PAIRING_EXPIRED)
                }
                return
            }
            delay(500)
        }
    }

    /**
     * An untrusted connection while this screen shows the QR. One responder at a time; it is tracked so cancelling or
     * failing the pairing closes it, and it is bounded by the window's expiry (a peer that passes TLS and then stalls
     * cannot keep this device in pairing mode). Nothing is trusted once the window closed.
     */
    private fun respond(r: Running, transport: SyncTransport) {
        val w = synchronized(lock) {
            val w = window
            if (w == null || responder != null) null else w.also { responder = transport }
        } ?: return transport.close()
        scope.launch {
            try {
                val peer = withTimeoutOrNull((w.expiresMillis - env.nowMillis()).coerceAtLeast(0)) {
                    SyncPairingSession(app, r.store.installation(), w, env.nowMillis, stepTimeoutMillis = pairingStepMillis)
                        .pair(transport, SyncPairingMethod.ShowQr, r.identity, env.deviceName(), env.platform, delegate)
                }
                transport.close()
                when {
                    peer == null -> fail(SyncUserError.Code.PAIRING_EXPIRED)
                    synchronized(lock) { window !== w } || env.nowMillis() >= w.expiresMillis -> Unit
                    else -> paired(r, peer, null, proposesAfterPairing(SyncPairingMethod.ShowQr))
                }
            } catch (e: Exception) {
                transport.close()
                // One bad connection (a wrong challenge, another app, a protocol error before the QR challenge was
                // presented) never ends the user's pairing: only this transport closes, the failure counts, and the QR
                // stays up until the window closes (three failures, expiry, cancel).
                // A code mismatch or a rejection the user saw ends the pairing on this screen too.
                if (e !is kotlinx.coroutines.CancellationException && synchronized(lock) { window === w && presented !== w } &&
                    w.closed == null && (w.allowsCode || !w.isChallengeSpent)) return@launch
                failed(e)
            } finally {
                synchronized(lock) { if (responder === transport) responder = null }
            }
        }
    }

    /** False only when [retryStalled] and the peer stalled mid-exchange (the caller may dial again); true otherwise. */
    private suspend fun pair(
        r: Running, transport: SyncTransport, method: SyncPairingMethod, endpoint: SyncEndpoint,
        deadline: Long = Long.MAX_VALUE, retryStalled: Boolean = false,
    ): Boolean {
        try {
            val peer = SyncPairingSession(app, r.store.installation(), null, env.nowMillis, stepTimeoutMillis = pairingStepMillis)
                .pair(transport, method, r.identity, env.deviceName(), env.platform, delegate)
            transport.close()
            // Nothing is trusted after the deadline, even if the last frames arrived in time.
            if (env.nowMillis() >= deadline) {
                fail(SyncUserError.Code.PAIRING_EXPIRED)
                return true
            }
            paired(r, peer, endpoint, proposesAfterPairing(method))
        } catch (e: dev.mochila.sync.SyncTransportException.TimedOut) {
            transport.close()
            env.diagnostics.record("pairing", "stalled" to dev.mochila.sync.SyncDiagnosticValue.Count(1))
            if (retryStalled) return false
            fail(SyncUserError.Code.PEER_NOT_FOUND, PAIRING_STALLED)
        } catch (e: Exception) {
            failed(e)
        }
        return true
    }

    private fun paired(r: Running, peer: SyncPeer, endpoint: SyncEndpoint?, proposes: Boolean) {
        // The same installation under a new key replaces the old pin and its grants in one transaction, and the user
        // is told (RFC «Never accept a changed key silently»).
        val replaced = r.store.peers().filter { it.installation == peer.installation && it.pin != peer.pin }.map { it.pin }
        r.store.transaction {
            for (old in replaced) r.store.forget(old)
            r.store.trust(peer)
        }
        if (replaced.isNotEmpty()) {
            for (old in replaced) (r.connector as? SyncTlsConnector)?.disconnect(old)
            synchronized(lock) { errors.removeAll { it.peer in replaced } }
            addError(SyncUserError(code = SyncUserError.Code.KEY_CHANGED, peer = peer.pin, message = keyChangedMessage(peer.name)))
            env.diagnostics.record("pairing", "keyChanged" to dev.mochila.sync.SyncDiagnosticValue.Peer(peer.pin))
        }
        (endpoint ?: env.peerEndpoint())?.let { r.engine.remember(it, peer.pin) }
        val device = SyncDeviceSummary(peer.pin, peer.name, peer.platform, SyncDeviceSummary.Status.NoSelection, null, 0)
        synchronized(lock) {
            window?.complete()
            window = null
            codeAnswer = null
            pairing = SyncPairingState.Paired(device)
            // One proposer per new pair (WIRE.md «Session engine»): the pairing responder (it showed the QR; in code
            // pairing the higher pin, which the other screen dials) chooses what to sync; the initiator waits for
            // that proposal and then approves or rejects it as a whole.
            if (proposes) draft(r, peer.pin)?.let { drafts[peer.pin] = it } else awaiting.add(peer.pin)
        }
        updateAwaitingRounds()
        r.engine.setPairing(false)
        scope.launch { refresh() }
    }

    private fun failed(e: Exception) {
        val code = when ((e as? SyncPairingException)?.code) {
            SyncPairingException.Code.EXPIRED, SyncPairingException.Code.RATE_LIMITED -> SyncUserError.Code.PAIRING_EXPIRED
            SyncPairingException.Code.CODE_MISMATCH -> SyncUserError.Code.CODE_MISMATCH
            SyncPairingException.Code.INCOMPATIBLE -> SyncUserError.Code.INCOMPATIBLE_VERSION
            else -> SyncUserError.Code.PAIRING_REJECTED
        }
        if (e is kotlinx.coroutines.CancellationException) return
        fail(code)
    }

    private fun fail(code: SyncUserError.Code, message: String? = null) {
        val engine = running?.engine
        synchronized(lock) {
            window?.cancel()
            window = null
            codeAnswer?.complete(false)
            codeAnswer = null
            responder?.close()
            responder = null
            pairing = SyncPairingState.Failed(SyncUserError(code = code, message = message ?: code.defaultMessage))
        }
        engine?.setPairing(false)
        scope.launch { refresh() }
    }

    private fun cancelPairing() {
        val job = synchronized(lock) {
            window?.cancel()
            window = null
            codeAnswer?.complete(false)
            codeAnswer = null
            responder?.close()
            responder = null
            pairing = SyncPairingState.Idle
            pairingJob.also { pairingJob = null }
        }
        job?.cancel()
        running?.engine?.setPairing(false)
    }

    // Selection

    private fun item(root: dev.mochila.sync.SyncRoot, selected: Boolean) =
        SyncSelectionItem(root.id, root.kind, root.title, root.parent, root.bytes, selected)

    /** A selection draft prefilled with the pair's current outgoing roots («Editar»); empty after pairing. */
    private fun draft(r: Running, peer: Sha256Hex): SyncProposalState? {
        val p = r.store.peer(peer) ?: return null
        val grant = r.store.grants(peer).lastOrNull { it.state != SyncGrantState.REVOKED }
        val current = grant?.outgoing?.map { it.id }?.toSet() ?: emptySet()
        val roots = r.adapter.roots()
        val parents = roots.associate { it.id to it.parent }
        // Ticked when the item or a recursive ancestor is granted (a library or folder covers its subtree).
        fun covered(id: WireUuid): Boolean = generateSequence(id) { parents[it] }.take(64).any { it in current }
        val outgoing = roots.map { item(it, covered(it.id)) }
        val incoming = grant?.incoming.orEmpty().map { root ->
            SyncSelectionItem(
                root.id, if (root.recursive) SyncRootKind.FOLDER else SyncRootKind.DOCUMENT,
                runCatching { r.adapter.title(root.id) }.getOrNull() ?: "Documento", null, 0, true,
            )
        }
        // A draft over a proposal this device already approved (it waits for a round) cannot be saved again on top of
        // it: the screen says it is approved and disables «Guardar» (Swift twin).
        val approved = grant?.state == SyncGrantState.APPROVED_LOCALLY
        return withCapacity(SyncProposalState(peer, p.name, outgoing, incoming, null, null, approvedLocally = approved, approvedRemotely = false))
    }

    /** The peer's proposal awaiting this user's decision: what it offers comes in, the active outgoing stays. */
    private fun proposalFor(p: SyncScopeProposal): SyncProposalState? {
        val r = running ?: return null
        val name = r.store.peer(p.peer)?.name ?: return null
        val outgoing = p.outgoing.map { SyncSelectionItem(it.id, it.kind, it.title, null, it.bytes ?: 0, true) }
        // ROOTS discloses each root's size, so this device checks its own space before approving (PRD «Before the
        // first transfer»): a download that does not fit keeps «Sin espacio» and cannot be approved.
        val localRoots = runCatching { r.adapter.roots() }.getOrDefault(emptyList())
        // The engine already rejects a kind that differs from the local root (PROTOCOL); never show one either.
        val incoming = incomingItems(p.incoming, localRoots) ?: return null
        // PRD «Existing libraries»: preview look-alikes before linking; they stay separate unless the user links them.
        val duplicates = runCatching { SyncDuplicates.suspected(localRoots, p.incoming) }.getOrDefault(emptyList())
        val linked = synchronized(lock) { links[p.peer] ?: emptySet() }.filter { id -> duplicates.any { it.remote == id } }.toSet()
        return withCapacity(
            SyncProposalState(p.peer, name, outgoing, incoming, null, null, approvedLocally = false, approvedRemotely = true, duplicates = duplicates, linked = linked),
        )
    }

    /**
     * Space per device as disclosed before approval. Sizes of what the peer offers are unknown until its plans
     * arrive, so the local download counts what is known (0 for a new pair); the free space is this volume's, with
     * the estimator's safety reserve. The binding check is CAPACITY inside the round.
     */
    private fun withCapacity(p: SyncProposalState): SyncProposalState {
        val free = env.freeSpace.freeBytes()
        val held = inSync(running?.store, p.peer)
        val down = coveredBytes(p.incoming, held)
        val up = coveredBytes(p.outgoing, held)
        val reserve = SyncDefaultCapacityEstimator.DEFAULT_SAFETY_RESERVE_BYTES
        val peak = SyncCapacityEstimate.selectionPeak(down, reserve)
        val local = SyncCapacitySummary(
            "Este dispositivo", SyncCapacityEstimate.megabytesUp(down), SyncCapacityEstimate.megabytesUp(peak),
            SyncCapacityEstimate.megabytesDown(free), peak <= free,
        )
        // The peer's free space is unknown until its CAPACITY arrives («Libres: se comprueba al conectar»); the
        // binding check is CAPACITY inside the round.
        val remotePeakMB = SyncCapacityEstimate.megabytesUp(SyncCapacityEstimate.selectionPeak(up, reserve))
        val remoteFreeMB = synchronized(lock) { remoteFree[p.peer] }
        val remote = SyncCapacitySummary(
            p.peerName, SyncCapacityEstimate.megabytesUp(up), remotePeakMB, remoteFreeMB, remoteFreeMB?.let { remotePeakMB <= it } ?: true,
        )
        return p.copy(local = local, remote = remote)
    }

    /**
     * «Aprobar» / «Guardar». A peer's proposal approved as offered completes its decision; one the user narrowed is
     * declined and the narrowed subset proposed back (both screens approve the exact selection). A draft with nothing
     * selected revokes access; one that only narrows the active grant takes effect at once without remote approval
     * (PRD «Either side can revoke access immediately»); anything that expands it is proposed.
     */
    private suspend fun approve(peer: Sha256Hex) {
        val r = running ?: return
        val (offer, decision) = synchronized(lock) {
            val o = offers[peer]
            val shown = o?.let { proposalFor(it) }
            // «Sin espacio»: a download that does not fit here cannot be approved; the offer stays for the user to
            // reject, or for the peer to reduce.
            if (o != null && shown == null) return
            if (o != null && shown != null && (shown.incoming + shown.outgoing).any { it.selected } && !shown.canApprove) return
            offers.remove(peer) to decisions.remove(peer)
        }
        if (offer != null) {
            // «Vincular»: the local document takes the offered ID with a parentless revision, so the next round finds
            // two histories and opens «Revisar versiones» (never a silent merge). The rest stay separate.
            val chosen = synchronized(lock) { links.remove(peer) ?: emptySet() }
            for (c in runCatching { SyncDuplicates.suspected(r.adapter.roots(), offer.incoming) }.getOrDefault(emptyList())) {
                if (c.remote !in chosen) continue
                runCatching { SyncDuplicates.link(c, r.store, r.adapter) }.onFailure { addError(SyncUserError(code = SyncUserError.Code.TRANSFER_FAILED, peer = peer)) }
            }
            if (decision != null) {
                decision.second.complete(true)
            } else {
                // The round that showed it ended unanswered: keep the approval (the engine reuses an approved epoch
                // without asking again) and ask for a round now.
                val active = r.store.grants(peer).firstOrNull { it.state == SyncGrantState.ACTIVE }
                r.store.saveGrant(SyncGrant(peer, offer.epoch, active?.outgoing ?: emptyList(), offeredRoots(offer), SyncGrantState.APPROVED_LOCALLY, env.nowMillis()))
                r.engine.handle(SyncLifecycleEvent.ManualSync(peer))
            }
            return
        }
        val draft = synchronized(lock) { drafts[peer] } ?: return
        val anySelected = (draft.outgoing + draft.incoming).any { it.selected }
        if (anySelected && !draft.canApprove) return
        val roots = { items: List<SyncSelectionItem> ->
            grantedRoots(items).map { SyncMessage.SubscribeRoot(it.id, it.kind != SyncRootKind.DOCUMENT) }.sortedBy { it.id }
        }
        save(r, peer, roots(draft.outgoing), roots(draft.incoming))
        synchronized(lock) { drafts.remove(peer) }
    }

    /**
     * «Rechazar» a peer's proposal, or «Cancelar» a draft. A proposal whose round already ended is declined when the
     * peer proposes it again (a round is asked for now so the proposer learns it soon).
     */
    private fun reject(peer: Sha256Hex) {
        val (offer, decision) = synchronized(lock) {
            drafts.remove(peer)
            links.remove(peer)
            offers.remove(peer) to decisions.remove(peer)
        }
        if (offer == null) return
        if (decision != null) {
            decision.second.complete(false)
        } else {
            synchronized(lock) { declined += offer.epoch }
            running?.engine?.handle(SyncLifecycleEvent.ManualSync(peer))
        }
    }

    /**
     * While waiting for a peer's first proposal, asks for a round every [Environment.awaitingRoundMillis] (never while
     * paused or in the background) so the proposal arrives even when the proposer cannot find this device.
     */
    private fun updateAwaitingRounds() {
        val interval = env.awaitingRoundMillis
        synchronized(lock) {
            if (interval <= 0 || awaiting.isEmpty()) {
                awaitingJob?.cancel()
                awaitingJob = null
                return
            }
            if (awaitingJob != null) return
            awaitingJob = scope.launch {
                while (true) {
                    delay(interval)
                    val peers = synchronized(lock) {
                        if (awaiting.isEmpty()) {
                            awaitingJob = null
                            return@launch
                        }
                        awaiting.filter { it !in sessions }
                    }
                    val engine = running?.engine ?: continue
                    if (!engine.state.foreground || engine.state.paused) continue
                    peers.forEach { engine.handle(SyncLifecycleEvent.ManualSync(it)) }
                }
            }
        }
    }

    private fun save(r: Running, peer: Sha256Hex, outgoing: List<SyncMessage.SubscribeRoot>, incoming: List<SyncMessage.SubscribeRoot>) {
        val now = env.nowMillis()
        val current = r.store.grants(peer).firstOrNull { it.state == SyncGrantState.ACTIVE }
        // By coverage, as the peer's engine judges it: a folder narrowed to some of its documents is a narrowing too
        // (F-148), not an expansion that waits for approval while the peer keeps the whole folder (Swift twin).
        val narrows = current != null && (runCatching { SyncScopeCoverage.narrows(outgoing, incoming, current, r.adapter) }.getOrNull()
            ?: (current.outgoing.map { it.id }.containsAll(outgoing.map { it.id }) && current.incoming.map { it.id }.containsAll(incoming.map { it.id })))
        r.store.transaction {
            val open = r.store.grants(peer).filter {
                it.state == SyncGrantState.PROPOSED || it.state == SyncGrantState.APPROVED_LOCALLY ||
                    (outgoing.isEmpty() && incoming.isEmpty() && it.state == SyncGrantState.ACTIVE)
            }
            open.forEach { r.store.saveGrant(it.copy(state = SyncGrantState.REVOKED, updatedAtMillis = now)) }
            when {
                // Nothing selected: access ends now, as «Quitar acceso» does; local copies stay.
                outgoing.isEmpty() && incoming.isEmpty() -> Unit
                // Narrowing takes effect immediately, without remote approval (RFC «Bilateral grants»).
                narrows -> {
                    // The new active epoch replaces the wider one.
                    r.store.saveGrant(current!!.copy(state = SyncGrantState.REVOKED, updatedAtMillis = now))
                    r.store.saveGrant(SyncGrant(peer, WireUuid.random(), outgoing, incoming, SyncGrantState.ACTIVE, now))
                }
                else -> r.store.saveGrant(SyncGrant(peer, WireUuid.random(), outgoing, incoming, SyncGrantState.PROPOSED, now))
            }
        }
        r.engine.handle(SyncLifecycleEvent.ManualSync(peer))
    }

    // State

    private fun addError(e: SyncUserError) = synchronized(lock) { errors += e }

    /** A selection action that changed nothing, with why (diagnostics only; the screen shows the state that refused it). */
    private fun selectionRefused(peer: Sha256Hex, reason: String) {
        env.diagnostics.record("selection", "peer" to SyncDiagnosticValue.Peer(peer), "refused" to SyncDiagnosticValue.Code(reason))
    }

    /** Rebuilds [state] from the store and the transient round, pairing and selection state. */
    fun refresh() {
        val r = running
        val consent = env.settings.consent()
        val paused = env.settings.paused()
        val stored = if (r != null && consent) runCatching { snapshot(r) }.getOrNull() else null
        synchronized(lock) {
            // An open draft is not a snapshot: roots created while it is open join it and the user's ticks stay.
            if (stored != null) for ((peer, d) in drafts.entries.toList()) {
                val merged = mergeRoots(d.outgoing, stored.roots)
                if (merged != d.outgoing) drafts[peer] = d.copy(outgoing = merged)
            }
            val proposals = drafts.values.toList() + offers.values.mapNotNull { proposalFor(it) }
            flow.value = SyncServiceState(
                consent = if (consent) SyncConsentState.ON else SyncConsentState.OFF,
                paused = paused,
                devices = stored?.devices?.map { d ->
                    val status = progress[d.pin] ?: deviceErrors[d.pin]?.let { SyncDeviceSummary.Status.Error(it) }
                        ?: if (d.pin in offers) SyncDeviceSummary.Status.AwaitingApproval else d.status
                    d.copy(status = status)
                } ?: emptyList(),
                pairing = pairing,
                proposals = proposals,
                reviews = stored?.reviews ?: emptyList(),
                trash = stored?.trash ?: emptyList(),
                errors = errors.toList(),
                detached = detached.toList(),
                synced = stored?.synced ?: emptySet(),
                outOfSelection = stored?.outOfSelection ?: emptyMap(),
                awaitingProposal = awaiting.toSet(),
            )
        }
    }

    private class Snapshot(
        val devices: List<SyncDeviceSummary>,
        val reviews: List<SyncReviewItem>,
        val trash: List<SyncTrashItem>,
        val synced: Set<WireUuid>,
        val outOfSelection: Map<WireUuid, Sha256Hex>,
        val roots: List<SyncRoot>,
    )

    /** The running adapter once consent is on (null before): apps map their local IDs through it, e.g. Lienzo's wireId. */
    val currentAdapter: SyncAdapter? get() = running?.adapter

    private fun snapshot(r: Running): Snapshot {
        val peers = r.store.peers().sortedBy { it.name }
        val names = SyncDisplayNames.names(peers)
        val authors = peers.associate { it.installation to (names[it.pin] ?: it.name) }
        val synced = HashSet<WireUuid>()
        val roots = runCatching { r.adapter.roots() }.getOrDefault(emptyList())
        fun scopeItems(granted: List<SyncMessage.SubscribeRoot>) = granted.distinctBy { it.id }.map { g ->
            roots.firstOrNull { it.id == g.id }?.let { SyncSelectionItem(it.id, it.kind, it.title, null, it.bytes, true) }
                ?: SyncSelectionItem(
                    g.id, if (g.recursive) SyncRootKind.FOLDER else SyncRootKind.DOCUMENT,
                    runCatching { r.adapter.title(g.id) }.getOrNull() ?: "Documento", null, 0, true,
                )
        }
        val devices = peers.map { p ->
            val grants = r.store.grants(p.pin)
            val active = grants.firstOrNull { it.state == SyncGrantState.ACTIVE }
            val docs = active?.let { g -> runCatching { r.adapter.documents(effective(g)) }.getOrDefault(emptyList()) } ?: emptyList()
            val documents = docs.size
            // Never claim a device is current (PRD «First use» 4): off the network it is «Sin conexión» with its last
            // contact; with changes it has not acknowledged, or before the first contact, it is pending.
            val waitingDocs = if (active != null) pendingSet(docs, p.pin, r.store, r.adapter) else emptySet()
            val waiting = waitingDocs.size
            // Containers (folders, the library) are listed by the scope line, not as documents; a folder that is also a
            // document (a Lienzo board with sub-boards) is listed, or its state vanished once it gained a child.
            val lines = docs.mapNotNull { doc ->
                val root = roots.firstOrNull { it.id == doc }
                if (root != null && !root.listsAsDocument) return@mapNotNull null
                SyncDocumentLine(
                    doc, root?.title ?: runCatching { r.adapter.title(doc) }.getOrNull() ?: "Documento", doc in waitingDocs,
                    inReview = doc in reviewed(p.pin, r.store),
                )
            }
            val status = when {
                grants.any { it.state == SyncGrantState.PROPOSED || it.state == SyncGrantState.APPROVED_LOCALLY } -> SyncDeviceSummary.Status.AwaitingApproval
                active == null -> SyncDeviceSummary.Status.NoSelection
                r.engine.hasKeyChanged(p.pin) -> SyncDeviceSummary.Status.Error(
                    SyncUserError(SyncIds.label("key-changed:" + p.pin.value), SyncUserError.Code.KEY_CHANGED, p.pin),
                )
                r.engine.isUnreachable(p.pin) -> SyncDeviceSummary.Status.Unreachable
                waiting > 0 || p.lastContactMillis == null -> SyncDeviceSummary.Status.Pending(if (waiting > 0) waiting else documents)
                else -> SyncDeviceSummary.Status.UpToDate
            }
            if (active != null) {
                synced += effective(active).map { it.id }
                synced += docs
            }
            SyncDeviceSummary(
                p.pin, names[p.pin] ?: p.name, p.platform, status, p.lastContactMillis, documents,
                scope = scopeItems(active?.let { it.outgoing + it.incoming } ?: emptyList()),
                proposed = scopeItems(grants.lastOrNull { it.state == SyncGrantState.PROPOSED }?.outgoing ?: emptyList()),
                synchronized = lines,
                approvedHere = grants.any { it.state == SyncGrantState.APPROVED_LOCALLY },
            )
        }
        val reviews = r.store.reviews().filter { it.state != SyncReviewRecord.State.RESOLVED }.map { v ->
            val preview = runCatching { r.adapter.reviewPreview(v) }.getOrNull()
            SyncReviewItem(
                v.id, v.doc, preview?.title ?: r.adapter.title(v.doc) ?: "Documento", names[v.peer] ?: "Otro dispositivo",
                v.state == SyncReviewRecord.State.WAITING, preview?.localSummary ?: "", preview?.remoteSummary ?: "",
                localEditedAtMillis = preview?.localEditedAtMillis, remoteEditedAtMillis = preview?.remoteEditedAtMillis,
                peer = v.peer,
            )
        }
        // Expired payloads are not restorable even before the maintenance pass marks them (never listed at 0 days).
        val now = env.nowMillis()
        val trash = SyncTrashLedger(r.store, r.adapter, env.nowMillis).trashed().filter { it.restorable && now < it.expiresAtMillis }.map { m ->
            // The deletion revision's author: a paired device's installation, or this one (null).
            val author = runCatching { r.store.revision(m.doc, m.deletion)?.author }.getOrNull()
            SyncTrashItem(m.doc, r.adapter.title(m.doc) ?: "Documento", author?.let { authors[it] }, m.receivedAtMillis, m.expiresAtMillis, m.affected.size)
        }
        val outOfSelection = runCatching { SyncOutOfSelection.compute(r.store, r.adapter) }.getOrDefault(emptyMap())
        return Snapshot(devices, reviews, trash, synced, outOfSelection, roots)
    }

    companion object {
        /** Shown when «Editar» could not read the library (a second attempt failed too). */
        const val SELECTION_FAILED = "No se pudo abrir «Qué sincronizar». Probá de nuevo."

        /**
         * Merges the library's current roots into an open draft: new ones join unticked unless a ticked folder covers
         * them, deleted ones leave, the user's ticks stay. An empty read (a failure) keeps the draft. Swift twin:
         * SyncController.mergeRoots.
         */
        fun mergeRoots(draft: List<SyncSelectionItem>, roots: List<SyncRoot>): List<SyncSelectionItem> {
            if (roots.isEmpty()) return draft
            val byId = draft.associateBy { it.id }
            val parents = roots.associate { it.id to it.parent }
            fun covered(id: WireUuid): Boolean {
                var next = parents[id]
                val seen = HashSet<WireUuid>()
                while (next != null && seen.add(next)) {
                    byId[next]?.let { return it.selected }
                    next = parents[next]
                }
                return false
            }
            return roots.map { r ->
                byId[r.id]?.copy(title = r.title, parent = r.parent, bytes = r.bytes)
                    ?: SyncSelectionItem(r.id, r.kind, r.title, r.parent, r.bytes, covered(r.id))
            }
        }

        const val ALSO_HERE = "también en este dispositivo: se sincroniza en ambos sentidos"

        /** The path an adapter's `restore` throws (INVALID_OBJECT) when the document is no longer held here. */
        const val RESTORE_GONE_PATH = "restore.doc"

        /** The notice for a restore of a document already deleted for good on this device (Swift twin `goneMessage`). */
        fun goneMessage(title: String) = "«$title» ya se eliminó definitivamente en este dispositivo. No se puede restaurar."

        /**
         * What the peer offers, as this user approves it. A root whose ID also names something on this device is shown
         * with the local title and kind (approving it shares this device's copy too, RFC «Bilateral grants»): the
         * peer's title is never trusted for local content, and the library always reads «Toda la biblioteca». null
         * when a declared kind differs from the local one. Swift twin: `SyncController.incomingItems`.
         */
        fun incomingItems(entries: List<SyncMessage.RootEntry>, local: List<SyncRoot>): List<SyncSelectionItem>? {
            val out = mutableListOf<SyncSelectionItem>()
            for (e in entries) {
                val l = local.firstOrNull { it.id == e.id }
                if (l == null) {
                    out += SyncSelectionItem(e.id, e.kind, e.title, null, e.bytes ?: 0, true)
                    continue
                }
                if (l.kind != e.kind) return null
                val title = if (l.kind == SyncRootKind.LIBRARY) "Toda la biblioteca" else "${l.title} ($ALSO_HERE)"
                out += SyncSelectionItem(e.id, l.kind, title, null, e.bytes ?: 0, true)
            }
            return out
        }

        internal fun endCode(end: SyncSessionSummary.End): String = when (end) {
            SyncSessionSummary.End.Done -> "done"
            SyncSessionSummary.End.Cancelled -> "cancelled"
            SyncSessionSummary.End.TimedOut -> "timedOut"
            is SyncSessionSummary.End.Error -> "error." + end.code.wire
            is SyncSessionSummary.End.Transport -> "transport"
        }

        /** The fields of the `sync session` diagnostics line (Swift twin: `SyncController.sessionFields`). */
        internal fun sessionFields(peer: Sha256Hex, summary: SyncSessionSummary, last: SyncSessionState?): List<Pair<String, SyncDiagnosticValue>> {
            val fields = mutableListOf<Pair<String, SyncDiagnosticValue>>(
                "peer" to SyncDiagnosticValue.Peer(peer),
                "end" to SyncDiagnosticValue.Code(endCode(summary.end)),
                "sent" to SyncDiagnosticValue.Count(summary.sent.size.toLong()),
                "received" to SyncDiagnosticValue.Count(summary.received.size.toLong()),
                "bytesIn" to SyncDiagnosticValue.Count(summary.bytesIn),
                "bytesOut" to SyncDiagnosticValue.Count(summary.bytesOut),
            )
            if (summary.end != SyncSessionSummary.End.Done && last != null) fields += "state" to SyncDiagnosticValue.Code(last.wire)
            return fields
        }

        /** Shown after re-pairing an installation that was trusted under another key. */
        fun keyChangedMessage(name: String) = "La identidad de «$name» cambió. Se reemplazó la vinculación anterior y sus selecciones."

        /** Shown when the scanned QR is this device's own (its pin equals the local identity's). */
        const val SELF_PAIRING = "Este código es de este mismo dispositivo. Escanealo desde el otro dispositivo."
        /** Shown when the other device stopped answering in the middle of pairing (each attempt bounded). */
        const val PAIRING_STALLED = "El otro dispositivo dejó de responder durante la vinculación. Volvé a intentarlo con el código a la vista en ambos."
        /** Connection attempts of a scanned QR when the other device stalls mid-exchange. */
        const val SCAN_ATTEMPTS = 3
        /** How long code pairing waits before dialing again a device that refused the connection. */
        const val CODE_RETRY_MILLIS = 1_000L
        /**
         * Whether this side of a pairing proposes the first selection: the responder ([SyncPairingMethod.ShowQr], used
         * for both the QR screen and the dialed code screen). The initiator (ScannedQr, Code) waits. Swift twin: same.
         */
        fun proposesAfterPairing(method: SyncPairingMethod): Boolean = method == SyncPairingMethod.ShowQr

        /** The roots a proposal offers, in the order the proposer sent them (SUBSCRIBE lists them in ROOTS order). */
        fun offeredRoots(p: SyncScopeProposal): List<SyncMessage.SubscribeRoot> =
            p.incoming.map { SyncMessage.SubscribeRoot(it.id, p.recursive[it.id] ?: (it.kind != SyncRootKind.DOCUMENT)) }

        fun remoteRevoked(name: String) = "$name quitó el acceso. Las copias locales se conservan."
        fun remoteDeclined(name: String) = "$name no aprobó la selección. Si le falta espacio, elegí menos contenido."

        /** Selected items not covered by a selected ancestor: what a grant names. */
        fun grantedRoots(items: List<SyncSelectionItem>): List<SyncSelectionItem> {
            val byId = items.associateBy { it.id }
            return items.filter { s ->
                s.selected && generateSequence(s.parent) { byId[it]?.parent }.take(64).none { byId[it]?.selected == true }
            }
        }

        /**
         * Bytes a selection covers: each granted root with everything under it, once. A peer's offer has no tree; its
         * items carry the sizes ROOTS disclosed.
         */
        /** Swift twin `selectionBytes(_:inSync:)`: documents both devices hold at the same head count 0. */
        fun coveredBytes(items: List<SyncSelectionItem>, inSync: (WireUuid) -> Boolean = { false }): Long {
            fun own(i: SyncSelectionItem) = if (i.kind == SyncRootKind.DOCUMENT && inSync(i.id)) 0L else i.bytes
            val sizes = dev.mochila.sync.SyncRoot.subtreeBytes(items.map { dev.mochila.sync.SyncRoot(it.id, it.kind, it.title, it.parent, own(it)) })
            return grantedRoots(items).sumOf { sizes[it.id] ?: own(it) }
        }

        /** True for a document whose local head this peer already holds (its acknowledged head equals ours). */
        fun inSync(store: SyncStore?, peer: Sha256Hex): (WireUuid) -> Boolean = { doc ->
            store != null && runCatching {
                val head = store.heads(doc).firstOrNull()
                head != null && store.acknowledgedHead(peer, doc) == head.rev
            }.getOrDefault(false)
        }

        /** Documents of the pair whose local head the peer has not acknowledged, plus local edits not exported yet. */
        fun pendingDocuments(docs: List<WireUuid>, peer: Sha256Hex, store: SyncStore, adapter: SyncAdapter): Int =
            pendingSet(docs, peer, store, adapter).size

        fun pendingSet(docs: List<WireUuid>, peer: Sha256Hex, store: SyncStore, adapter: SyncAdapter): Set<WireUuid> {
            if (docs.isEmpty()) return emptySet()
            val waiting = HashSet<WireUuid>()
            runCatching { adapter.changes(store.generationCursor()).documents }.getOrNull()?.let { feed -> waiting += feed.filter { it in docs.toSet() } }
            for (doc in docs) {
                if (doc in waiting) continue
                val head = runCatching { store.heads(doc).firstOrNull()?.rev }.getOrNull() ?: continue
                if (runCatching { store.acknowledgedHead(peer, doc) }.getOrNull() != head) waiting += doc
            }
            // A document in an open review waits on the user, not on the next encounter (fix round 2).
            return waiting - reviewed(peer, store)
        }

        /** Documents with an open «Revisar versiones» against [peer]. */
        fun reviewed(peer: Sha256Hex, store: SyncStore): Set<WireUuid> =
            runCatching { store.reviews() }.getOrDefault(emptyList())
                .filter { it.peer == peer && it.state != SyncReviewRecord.State.RESOLVED }.map { it.doc }.toSet()

        /** The union of both directions' roots: what a pair keeps in step (the engine's own rule). */
        fun effective(g: SyncGrant): List<SyncMessage.SubscribeRoot> {
            val byId = HashMap<WireUuid, Boolean>()
            for (r in g.outgoing + g.incoming) byId[r.id] = (byId[r.id] ?: false) || r.recursive
            return byId.keys.sorted().map { SyncMessage.SubscribeRoot(it, byId.getValue(it)) }
        }
    }
}

/** Forwards to the platform discovery and remembers what it saw, for code pairing with not-yet-trusted services. */
internal class TeeDiscovery(private val base: SyncDiscovery) : SyncDiscovery {
    private val seen = LinkedHashMap<String, SyncDiscoveredService>()

    @Synchronized fun services(): List<SyncDiscoveredService> = seen.values.toList()

    override fun advertise(alias: String, app: String, port: Int) = base.advertise(alias, app, port)
    override fun stopAdvertising() = base.stopAdvertising()

    override fun browse(app: String, events: (SyncDiscoveryEvent) -> Unit) {
        base.browse(app) { e ->
            synchronized(this) {
                when (e) {
                    is SyncDiscoveryEvent.Found -> seen[e.service.alias] = e.service
                    is SyncDiscoveryEvent.Lost -> seen.remove(e.alias)
                    is SyncDiscoveryEvent.Failed -> {}
                }
            }
            events(e)
        }
    }

    override fun stopBrowsing() {
        synchronized(this) { seen.clear() }
        base.stopBrowsing()
    }
}
