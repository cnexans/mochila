package dev.lienzo.app.sync

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncActivity
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncCapacityEstimate
import dev.mochila.sync.SyncCapacitySummary
import dev.mochila.sync.SyncConnector
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncDeviceSummary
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
import dev.mochila.sync.SyncOutOfSelection
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingPayload
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncProposalState
import dev.mochila.sync.SyncReviewItem
import dev.mochila.sync.SyncReviewLedger
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRootKind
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
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncStore
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTrashItem
import dev.mochila.sync.SyncTrashLedger
import dev.mochila.sync.SyncUserError
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.net.SyncPairingSession
import dev.mochila.sync.net.SyncPairingWindow
import dev.mochila.sync.net.SyncTlsConnector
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
 * The real [SyncService] behind «Dispositivos» (RFC «Consent and lifecycle», «Connection lifecycle»). It owns the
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
 * The Libreta app keeps a twin of this file (dev.libreta.app.sync.SyncController); keep them in step.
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
        val diagnostics: SyncDiagnostics = SyncDiagnostics(),
        val nowMillis: () -> Long = System::currentTimeMillis,
        /** Code (SAS) pairing: opens a connection that accepts any listener key (the SAS binds both pins). */
        val codeConnect: suspend (SyncConnector, SyncEndpoint) -> SyncTransport = { c, e ->
            (c as? SyncTlsConnector)?.connectForCodePairing(e) ?: throw SyncPairingException(SyncPairingException.Code.INCOMPATIBLE)
        },
        /**
         * Code (SAS) pairing in the product UI. Off until the human security review signs it off (REVIEW.md «Code
         * pairing gate»), as on Apple; the SAS engine tests keep covering it.
         */
        val codePairing: Boolean = false,
        /** How long a peer's proposal waits for this user's decision inside a round. */
        val decisionTimeoutMillis: Long = 100_000,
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
    private val flow = MutableStateFlow(SyncServiceState(consent = if (env.settings.consent()) SyncConsentState.ON else SyncConsentState.OFF, paused = env.settings.paused()))
    override val state: StateFlow<SyncServiceState> = flow.asStateFlow()

    @Volatile private var running: Running? = null
    private var foreground = false
    private var networkAvailable: Boolean? = null
    private var pairing: SyncPairingState = SyncPairingState.Idle
    private var window: SyncPairingWindow? = null
    private var pairingJob: Job? = null
    private var codeAnswer: CompletableDeferred<Boolean>? = null
    /** The untrusted connection being paired while this screen shows the QR (closed on cancel or failure). */
    private var responder: SyncTransport? = null
    private val drafts = LinkedHashMap<Sha256Hex, SyncProposalState>()
    private val decisions = HashMap<Sha256Hex, Pair<SyncScopeProposal, CompletableDeferred<Boolean>>>()
    private val sessions = HashMap<Sha256Hex, SyncSession>()
    private val progress = HashMap<Sha256Hex, SyncDeviceSummary.Status>()
    private val deviceErrors = HashMap<Sha256Hex, SyncUserError>()
    private val errors = ArrayList<SyncUserError>()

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
                val p = drafts[action.peer] ?: decisions[action.peer]?.let { proposalFor(it.first) } ?: return@synchronized
                fun flip(items: List<SyncSelectionItem>) = items.map { if (it.id == action.item) it.copy(selected = !it.selected) else it }
                drafts[action.peer] = withCapacity(if (action.incoming) p.copy(incoming = flip(p.incoming)) else p.copy(outgoing = flip(p.outgoing)))
            }
            is SyncServiceAction.ApproveSelection -> approve(action.peer)
            is SyncServiceAction.CancelSelection -> {
                synchronized(lock) { drafts.remove(action.peer); decisions.remove(action.peer) }?.second?.complete(false)
            }
            is SyncServiceAction.EditSelection -> {
                val r = running ?: return
                val draft = draft(r, action.peer) ?: return
                synchronized(lock) { if (action.peer !in drafts) drafts[action.peer] = draft }
            }
            is SyncServiceAction.RevokeAll -> {
                val r = running ?: return
                r.store.transaction {
                    r.store.grants(action.peer).filter { it.state != SyncGrantState.REVOKED }.forEach {
                        r.store.saveGrant(it.copy(state = SyncGrantState.REVOKED, updatedAtMillis = env.nowMillis()))
                    }
                }
                synchronized(lock) { sessions[action.peer] }?.cancel()
                r.engine.handle(SyncLifecycleEvent.ManualSync(action.peer))
            }
            is SyncServiceAction.Forget -> {
                val r = running ?: return
                synchronized(lock) { sessions[action.peer] }?.cancel()
                (r.connector as? SyncTlsConnector)?.disconnect(action.peer)
                r.store.forget(action.peer)
                synchronized(lock) {
                    drafts.remove(action.peer)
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
                SyncTrashLedger(r.store, r.adapter, env.nowMillis).restore(action.doc, SyncVisibility(setOf(action.doc)))
                r.engine.handle(SyncLifecycleEvent.DurableWrite)
            }
            is SyncServiceAction.DismissError -> synchronized(lock) {
                errors.removeAll { it.id == action.id }
                deviceErrors.entries.removeAll { it.value.id == action.id }
            }
            is SyncServiceAction.CancelSync -> synchronized(lock) { sessions[action.peer] }?.cancel()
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
            engine.onUntrustedConnection = { transport -> respond(r, transport) }
            engine.onChange = { _, _ -> scope.launch { refresh() } }
            running = r
            networkAvailable?.let { engine.handle(SyncLifecycleEvent.NetworkChanged(it)) }
            if (foreground) engine.handle(SyncLifecycleEvent.Foreground)
            if (env.changePollMillis > 0) scope.launch { watchGeneration(r) }
            return r
        }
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
            progress[peer] = SyncDeviceSummary.Status.Syncing(0, 0)
            deviceErrors.remove(peer)
        }
        refresh()
        val summary = try {
            session.run(transport)
        } finally {
            synchronized(lock) {
                sessions.remove(peer)
                progress.remove(peer)
            }
        }
        val failure = userError(summary.end, peer)
        synchronized(lock) { if (failure != null) deviceErrors[peer] = failure }
        refresh()
        if (summary.end != SyncSessionSummary.End.Done) throw IllegalStateException("round ended: ${summary.end::class.simpleName}")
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

    private fun hooks(peer: Sha256Hex) = object : SyncSessionHooks {
        override suspend fun decide(proposal: SyncScopeProposal): Boolean {
            val answer = CompletableDeferred<Boolean>()
            synchronized(lock) {
                decisions.put(peer, proposal to answer)?.second?.complete(false)
                drafts.remove(peer)
            }
            refresh()
            val approved = withTimeoutOrNull(env.decisionTimeoutMillis) { answer.await() } ?: false
            synchronized(lock) { if (decisions[peer]?.second === answer) decisions.remove(peer) }
            refresh()
            return approved
        }

        override fun event(event: SyncSessionEvent) {
            when (event) {
                is SyncSessionEvent.Transferred -> synchronized(lock) { progress[peer] = SyncDeviceSummary.Status.Syncing(event.bytes, event.of) }
                is SyncSessionEvent.Error -> {
                    val e = SyncUserError(code = errorCode(event.code), peer = peer)
                    synchronized(lock) { deviceErrors[peer] = e }
                }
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
            // Code (SAS) pairing stays off until its security review is signed off (REVIEW.md «Code pairing gate»),
            // as on Apple; QR pairing covers every pair.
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
                        val endpoints = env.localEndpoints(port).take(SyncPairingUri.MAX_ENDPOINTS)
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
                    if (p.expiresMillis?.let { env.nowMillis() >= it } == true) return@launch fail(SyncUserError.Code.PAIRING_EXPIRED)
                    val deadline = minOf(p.expiresMillis ?: Long.MAX_VALUE, env.nowMillis() + SyncPairingWindow.DURATION_MILLIS)
                    var transport: SyncTransport? = null
                    var used: SyncEndpoint? = null
                    for (e in listOf(p.endpoint) + p.alternateEndpoints) {
                        transport = runCatching { r.connector.connect(e, p.pin) }.getOrNull()
                        if (transport != null) { used = e; break }
                    }
                    if (transport == null || used == null) return@launch fail(SyncUserError.Code.PEER_NOT_FOUND)
                    // The whole exchange ends at the deadline: a peer that stalls never keeps this screen pairing.
                    val done = withTimeoutOrNull((deadline - env.nowMillis()).coerceAtLeast(0)) { pair(r, transport, method, used, deadline); true }
                    if (done == null) {
                        transport.close()
                        fail(SyncUserError.Code.PAIRING_EXPIRED)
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
        val trusted = { pin: Sha256Hex -> r.store.peer(pin) != null }
        while (synchronized(lock) { window === w } && w.isOpen) {
            for (s in r.discovery.services()) {
                if (!tried.add(s.endpoint)) continue
                val t = runCatching { env.codeConnect(r.connector, s.endpoint) }.getOrNull() ?: continue
                if (t.peerPin == r.identity.pin || trusted(t.peerPin) || r.identity.pin > t.peerPin) {
                    t.close()
                    continue
                }
                pair(r, t, SyncPairingMethod.Code, s.endpoint)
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
                    SyncPairingSession(app, r.store.installation(), w, env.nowMillis)
                        .pair(transport, SyncPairingMethod.ShowQr, r.identity, env.deviceName(), env.platform, delegate)
                }
                transport.close()
                when {
                    peer == null -> fail(SyncUserError.Code.PAIRING_EXPIRED)
                    synchronized(lock) { window !== w } || env.nowMillis() >= w.expiresMillis -> Unit
                    else -> paired(r, peer, null)
                }
            } catch (e: Exception) {
                transport.close()
                failed(e)
            } finally {
                synchronized(lock) { if (responder === transport) responder = null }
            }
        }
    }

    private suspend fun pair(
        r: Running, transport: SyncTransport, method: SyncPairingMethod, endpoint: SyncEndpoint,
        deadline: Long = Long.MAX_VALUE,
    ) {
        try {
            val peer = SyncPairingSession(app, r.store.installation(), null, env.nowMillis)
                .pair(transport, method, r.identity, env.deviceName(), env.platform, delegate)
            transport.close()
            // Nothing is trusted after the deadline, even if the last frames arrived in time.
            if (env.nowMillis() >= deadline) return fail(SyncUserError.Code.PAIRING_EXPIRED)
            paired(r, peer, endpoint)
        } catch (e: Exception) {
            failed(e)
        }
    }

    private fun paired(r: Running, peer: SyncPeer, endpoint: SyncEndpoint?) {
        r.store.trust(peer)
        endpoint?.let { r.engine.remember(it, peer.pin) }
        val device = SyncDeviceSummary(peer.pin, peer.name, peer.platform, SyncDeviceSummary.Status.NoSelection, null, 0)
        synchronized(lock) {
            window?.complete()
            window = null
            codeAnswer = null
            pairing = SyncPairingState.Paired(device)
            draft(r, peer.pin)?.let { drafts[peer.pin] = it }
        }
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

    private fun fail(code: SyncUserError.Code) {
        val engine = running?.engine
        synchronized(lock) {
            window?.cancel()
            window = null
            codeAnswer?.complete(false)
            codeAnswer = null
            responder?.close()
            responder = null
            pairing = SyncPairingState.Failed(SyncUserError(code = code))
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
        val current = r.store.grants(peer).lastOrNull { it.state != SyncGrantState.REVOKED }?.outgoing?.map { it.id }?.toSet() ?: emptySet()
        val outgoing = r.adapter.roots().map { item(it, it.id in current) }
        return withCapacity(SyncProposalState(peer, p.name, outgoing, emptyList(), null, null, approvedLocally = false, approvedRemotely = false))
    }

    /** The peer's proposal awaiting this user's decision: what it offers comes in, the active outgoing stays. */
    private fun proposalFor(p: SyncScopeProposal): SyncProposalState? {
        val r = running ?: return null
        val name = r.store.peer(p.peer)?.name ?: return null
        val outgoing = p.outgoing.map { SyncSelectionItem(it.id, it.kind, it.title, null, 0, true) }
        val incoming = p.incoming.map { SyncSelectionItem(it.id, it.kind, it.title, null, 0, true) }
        return withCapacity(SyncProposalState(p.peer, name, outgoing, incoming, null, null, approvedLocally = false, approvedRemotely = true))
    }

    /**
     * Space per device as disclosed before approval. Sizes of what the peer offers are unknown until its plans
     * arrive, so the local download counts what is known (0 for a new pair); the free space is this volume's, with
     * the estimator's safety reserve. The binding check is CAPACITY inside the round.
     */
    private fun withCapacity(p: SyncProposalState): SyncProposalState {
        val free = env.freeSpace.freeBytes()
        val down = p.incoming.filter { it.selected }.sumOf { it.bytes }
        val up = p.outgoing.filter { it.selected && it.kind == SyncRootKind.DOCUMENT }.sumOf { it.bytes }
        val reserve = SyncDefaultCapacityEstimator.DEFAULT_SAFETY_RESERVE_BYTES
        val peak = SyncCapacityEstimate.selectionPeak(down, reserve)
        val local = SyncCapacitySummary(
            "Este dispositivo", SyncCapacityEstimate.megabytesUp(down), SyncCapacityEstimate.megabytesUp(peak),
            SyncCapacityEstimate.megabytesDown(free), peak <= free,
        )
        val remote = SyncCapacitySummary(p.peerName, SyncCapacityEstimate.megabytesUp(up),
            SyncCapacityEstimate.megabytesUp(SyncCapacityEstimate.selectionPeak(up, reserve)), 0, true)
        return p.copy(local = local, remote = remote)
    }

    private suspend fun approve(peer: Sha256Hex) {
        val r = running ?: return
        val decision = synchronized(lock) { decisions.remove(peer) }
        if (decision != null) {
            synchronized(lock) { drafts.remove(peer) }
            decision.second.complete(true)
            return
        }
        val draft = synchronized(lock) { drafts[peer] } ?: return
        if (!draft.canApprove) return
        val selected = draft.outgoing.filter { it.selected }
        val ids = selected.map { it.id }.toSet()
        // A selected folder already covers its selected descendants.
        val roots = selected.filter { s -> generateSequence(s.parent) { p -> draft.outgoing.firstOrNull { it.id == p }?.parent }.none { it in ids } }
            .map { SyncMessage.SubscribeRoot(it.id, it.kind != SyncRootKind.DOCUMENT) }
            .sortedBy { it.id }
        val now = env.nowMillis()
        r.store.transaction {
            val active = r.store.grants(peer).firstOrNull { it.state == SyncGrantState.ACTIVE }
            val narrows = active != null && active.outgoing.map { it.id }.toSet().containsAll(roots.map { it.id })
            r.store.grants(peer).filter { it.state == SyncGrantState.PROPOSED }.forEach { r.store.saveGrant(it.copy(state = SyncGrantState.REVOKED, updatedAtMillis = now)) }
            when {
                // Nothing left on either side: the same as «Dejar de sincronizar todo».
                roots.isEmpty() && (active == null || active.incoming.isEmpty()) ->
                    r.store.grants(peer).filter { it.state != SyncGrantState.REVOKED }
                        .forEach { r.store.saveGrant(it.copy(state = SyncGrantState.REVOKED, updatedAtMillis = now)) }
                // Narrowing takes effect at once without remote approval (RFC «Bilateral grants»): a new active epoch
                // replaces the wider one; the next round tells the peer.
                narrows -> {
                    r.store.saveGrant(active!!.copy(state = SyncGrantState.REVOKED, updatedAtMillis = now))
                    r.store.saveGrant(SyncGrant(peer, WireUuid.random(), roots, active.incoming, SyncGrantState.ACTIVE, now))
                }
                // Expanding needs both approvals again; the current agreement stays until then.
                else -> r.store.saveGrant(SyncGrant(peer, WireUuid.random(), roots, emptyList(), SyncGrantState.PROPOSED, now))
            }
        }
        synchronized(lock) { drafts.remove(peer) }
        r.engine.handle(SyncLifecycleEvent.ManualSync(peer))
    }

    // State

    private fun addError(e: SyncUserError) = synchronized(lock) { errors += e }

    /** Rebuilds [state] from the store and the transient round, pairing and selection state. */
    fun refresh() {
        val r = running
        val consent = env.settings.consent()
        val paused = env.settings.paused()
        val stored = if (r != null && consent) runCatching { snapshot(r) }.getOrNull() else null
        synchronized(lock) {
            val proposals = drafts.values.toList() + decisions.values.mapNotNull { (p, _) -> proposalFor(p) }
            flow.value = SyncServiceState(
                consent = if (consent) SyncConsentState.ON else SyncConsentState.OFF,
                paused = paused,
                devices = stored?.devices?.map { d ->
                    val status = progress[d.pin] ?: deviceErrors[d.pin]?.let { SyncDeviceSummary.Status.Error(it) }
                        ?: if (d.pin in decisions) SyncDeviceSummary.Status.AwaitingApproval else d.status
                    d.copy(status = status)
                } ?: emptyList(),
                pairing = pairing,
                proposals = proposals,
                reviews = stored?.reviews ?: emptyList(),
                trash = stored?.trash ?: emptyList(),
                errors = errors.toList(),
                outOfSelection = stored?.outOfSelection ?: emptyMap(),
            )
        }
    }

    private class Snapshot(
        val devices: List<SyncDeviceSummary>,
        val reviews: List<SyncReviewItem>,
        val trash: List<SyncTrashItem>,
        val outOfSelection: Map<WireUuid, Sha256Hex>,
    )

    /** Local board ID → its logical (wire) ID once sync runs; null before consent or for a board never mapped. */
    fun wireId(localId: String): WireUuid? =
        (running?.adapter as? dev.lienzo.sync.LienzoSyncAdapter)?.ids?.logical(dev.lienzo.sync.LienzoSyncIds.Kind.BOARD, localId)

    private fun snapshot(r: Running): Snapshot {
        val peers = r.store.peers().sortedBy { it.name }
        val names = peers.associate { it.pin to it.name }
        val devices = peers.map { p ->
            val grants = r.store.grants(p.pin)
            val active = grants.firstOrNull { it.state == SyncGrantState.ACTIVE }
            val status = when {
                grants.any { it.state == SyncGrantState.PROPOSED || it.state == SyncGrantState.APPROVED_LOCALLY } -> SyncDeviceSummary.Status.AwaitingApproval
                active == null -> SyncDeviceSummary.Status.NoSelection
                else -> SyncDeviceSummary.Status.UpToDate
            }
            val documents = active?.let { g -> runCatching { r.adapter.documents(effective(g)).size }.getOrDefault(0) } ?: 0
            SyncDeviceSummary(p.pin, p.name, p.platform, status, p.lastContactMillis, documents)
        }
        val reviews = r.store.reviews().filter { it.state != SyncReviewRecord.State.RESOLVED }.map { v ->
            val preview = runCatching { r.adapter.reviewPreview(v) }.getOrNull()
            SyncReviewItem(
                v.id, v.doc, preview?.title ?: r.adapter.title(v.doc) ?: "Documento", names[v.peer] ?: "Otro dispositivo",
                v.state == SyncReviewRecord.State.WAITING, preview?.localSummary ?: "", preview?.remoteSummary ?: "",
            )
        }
        val trash = SyncTrashLedger(r.store, r.adapter, env.nowMillis).trashed().filter { it.restorable }.map { m ->
            SyncTrashItem(m.doc, r.adapter.title(m.doc) ?: "Documento", null, m.receivedAtMillis, m.expiresAtMillis, m.affected.size)
        }
        val outOfSelection = runCatching { SyncOutOfSelection.compute(r.store, r.adapter) }.getOrDefault(emptyMap())
        return Snapshot(devices, reviews, trash, outOfSelection)
    }

    companion object {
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
