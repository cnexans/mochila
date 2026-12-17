package dev.mochila.sync

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

// The lifecycle and consent controller (RFC «Consent and lifecycle», «Connection lifecycle» 1 and 5; REVIEW P0-4).
// Swift twin: Lifecycle/SyncLifecycleEngine.swift; the behavior and tests mirror it.

/** Why a round started. */
enum class SyncRoundTrigger(override val wire: String) : WireEnum {
    FOREGROUND("foreground"), DISCOVERY("discovery"), RECONNECT("reconnect"), MANUAL("manual"),
    DURABLE_WRITE("durableWrite"), RETRY("retry"), INCOMING("incoming"),
}

/** Runs one session over a verified transport. Throwing is a failed round; the engine closes the transport after. */
fun interface SyncRoundRunner {
    suspend fun runRound(peer: Sha256Hex, transport: SyncTransport, trigger: SyncRoundTrigger)
}

/** Where consent and pause persist; [SyncStoreLifecycleSettings] adapts a [SyncStore]. */
interface SyncLifecycleSettings {
    fun consent(): Boolean
    fun setConsent(granted: Boolean)
    fun paused(): Boolean
    fun setPaused(paused: Boolean)
}

class SyncStoreLifecycleSettings(val store: SyncStore) : SyncLifecycleSettings {
    override fun consent() = store.isEnabled() && store.consent()
    override fun setConsent(granted: Boolean) {
        if (granted) store.enable()
        if (store.isEnabled()) store.setConsent(granted)
    }
    override fun paused() = store.isEnabled() && store.paused()
    override fun setPaused(paused: Boolean) {
        if (store.isEnabled()) store.setPaused(paused)
    }
}

/** Consent and pause in memory; consent defaults to off. */
class SyncMemoryLifecycleSettings(consent: Boolean = false, paused: Boolean = false) : SyncLifecycleSettings {
    @Volatile private var granted = consent
    @Volatile private var isPaused = paused

    override fun consent() = granted
    override fun setConsent(granted: Boolean) {
        this.granted = granted
    }
    override fun paused() = isPaused
    override fun setPaused(paused: Boolean) {
        isPaused = paused
    }
}

data class SyncLifecycleConfiguration(
    val app: String,
    val debounceMillis: Long = 2_000,
    val backoff: SyncBackoff = SyncBackoff(),
    /** 0 picks a free port; the e2e harness fixes it for emulator NAT forwarding (Debug only). */
    val listenPort: Int = 0,
    val manualTimeoutMillis: Long = 60_000,
    /**
     * A discovery event does not start a round with a peer reached successfully this recently: NSD reports the same
     * service again and again on a stable LAN, and local edits and incoming rounds have their own triggers.
     */
    val discoveryQuietMillis: Long = 60_000,
)

class SyncLifecycleEngine(
    val configuration: SyncLifecycleConfiguration,
    val localPin: Sha256Hex,
    private val settings: SyncLifecycleSettings,
    private val trustedPins: () -> List<Sha256Hex>,
    private val discovery: SyncDiscovery,
    private val connector: SyncConnector,
    private val runner: SyncRoundRunner,
    private val clock: SyncScheduler = SyncSystemScheduler(),
    private val random: SyncRandom = SyncSystemRandom(),
    val diagnostics: SyncDiagnostics = SyncDiagnostics(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : SyncLifecycleController {
    private class Connection(val id: Int, val outgoing: Boolean) {
        @Volatile var transport: SyncTransport? = null
        @Volatile var job: Job? = null
        @Volatile var cancelled = false

        fun cancel() {
            cancelled = true
            transport?.close()
            job?.cancel()
        }
    }

    private class Peer {
        var connection: Connection? = null
        var pending: SyncRoundTrigger? = null
        var failures = 0
        var notBefore = 0L
        var retry: SyncCancellable? = null
        /** Whether the last round with this peer (either direction) ran; null before the first attempt. */
        var reached: Boolean? = null
        /** When the last successful round with this peer ended (engine clock). */
        var lastSuccess: Long? = null
        /** A known endpoint of this peer failed key verification and nothing succeeded since (Swift twin). */
        var keyChanged = false
    }

    private enum class Outcome { SUCCESS, FAILURE, NOT_FOUND }

    private val lock = ReentrantLock()
    private var st = SyncLifecycleState(consent = settings.consent(), paused = settings.paused())
    private var networkAvailable = true
    private var manualPeer: Sha256Hex? = null
    private var manualTimer: SyncCancellable? = null
    private var browsing = false
    private var listening = false
    private var listenGeneration = 0
    private var port: Int? = null
    /**
     * The port the listener last bound. A listener closed by background, pause or a network change reopens on it when
     * it is still free, so a QR shown before (its `ep` names this port) and remembered endpoints stay valid (Swift twin).
     */
    private var lastPort: Int? = null
    private var alias: String? = null
    private val services = sortedMapOf<String, SyncDiscoveredService>()
    private val aliasPins = HashMap<String, Sha256Hex>()
    private val endpoints = HashMap<Sha256Hex, SyncEndpoint>()
    private val peers = HashMap<Sha256Hex, Peer>()
    private var debounceTimer: SyncCancellable? = null
    private var nextConnection = 0

    /** Connections from untrusted keys while a pairing window is open. */
    @Volatile var onUntrustedConnection: ((SyncTransport) -> Unit)? = null

    /** Called after every state or activity change. */
    @Volatile var onChange: ((SyncLifecycleState, Set<SyncActivity>) -> Unit)? = null

    override val state: SyncLifecycleState get() = lock.withLock { st }
    override val activity: Set<SyncActivity> get() = lock.withLock { allowed() }
    val listeningPort: Int? get() = lock.withLock { port }
    val advertisedAlias: String? get() = lock.withLock { alias }
    val connectedPeers: List<Sha256Hex> get() = lock.withLock { peers.filter { it.value.connection != null }.keys.sorted() }

    /** Consecutive failures and the earliest automatic retry time (clock millis). */
    fun backoff(peer: Sha256Hex): Pair<Int, Long> = lock.withLock { (peers[peer]?.failures ?: 0) to (peers[peer]?.notBefore ?: 0) }

    /**
     * True when the last attempt to reach this peer found no endpoint presenting its key or failed, and nothing has
     * succeeded since: the UI shows «Sin conexión» with the last contact instead of claiming it is current.
     */
    fun isUnreachable(peer: Sha256Hex): Boolean = lock.withLock { peers[peer]?.reached == false }

    /** True when an endpoint known to belong to this peer failed key verification and nothing has succeeded since. */
    fun hasKeyChanged(peer: Sha256Hex): Boolean = lock.withLock { peers[peer]?.keyChanged ?: false }

    override fun handle(event: SyncLifecycleEvent) {
        lock.withLock {
            when (event) {
                SyncLifecycleEvent.Foreground -> {
                    st = st.copy(foreground = true, networkPermission = if (st.networkPermission == false) null else st.networkPermission)
                    log("lifecycle", "event" to code("foreground"))
                    apply()
                    requestRounds(SyncRoundTrigger.FOREGROUND)
                }
                SyncLifecycleEvent.Background -> {
                    st = st.copy(foreground = false)
                    log("lifecycle", "event" to code("background"))
                    apply()
                }
                is SyncLifecycleEvent.NetworkPermission -> {
                    st = st.copy(networkPermission = event.granted)
                    log("lifecycle", "event" to code("permission"), "granted" to SyncDiagnosticValue.Flag(event.granted))
                    apply()
                    if (event.granted) requestRounds(SyncRoundTrigger.RECONNECT)
                }
                is SyncLifecycleEvent.NetworkChanged -> {
                    networkAvailable = event.available
                    log("lifecycle", "event" to code("network"), "available" to SyncDiagnosticValue.Flag(event.available))
                    if (event.available) {
                        if (browsing) {
                            browsing = false
                            discovery.stopBrowsing()
                            services.clear()
                        }
                        apply()
                        requestRounds(SyncRoundTrigger.RECONNECT)
                    } else {
                        apply()
                    }
                }
                SyncLifecycleEvent.DurableWrite -> {
                    if (SyncActivity.EXCHANGE !in allowed()) return
                    debounceTimer?.cancel()
                    debounceTimer = clock.schedule(configuration.debounceMillis) {
                        lock.withLock {
                            debounceTimer = null
                            requestRounds(SyncRoundTrigger.DURABLE_WRITE)
                        }
                    }
                }
                is SyncLifecycleEvent.ManualSync -> manualSync(event.peer)
            }
            notifyChange()
        }
    }

    override fun setConsent(granted: Boolean) {
        lock.withLock {
            settings.setConsent(granted)
            st = st.copy(consent = granted)
            if (!granted) {
                endManualEncounter(false)
                st = st.copy(pairing = false)
            }
            log("consent", "granted" to SyncDiagnosticValue.Flag(granted))
            apply()
            if (granted) requestRounds(SyncRoundTrigger.FOREGROUND)
            notifyChange()
        }
    }

    override fun setPaused(paused: Boolean) {
        lock.withLock {
            settings.setPaused(paused)
            st = st.copy(paused = paused)
            if (!paused) endManualEncounter(false)
            log("pause", "paused" to SyncDiagnosticValue.Flag(paused))
            apply()
            if (!paused) requestRounds(SyncRoundTrigger.FOREGROUND)
            notifyChange()
        }
    }

    /**
     * Opens or closes the pairing window: advertise and listen even while paused; untrusted keys go to pairing. Trusted
     * peers still get no rounds while paused. Only the side showing the QR opens it.
     */
    fun setPairing(open: Boolean) {
        lock.withLock {
            st = st.copy(pairing = open)
            log("pairing", "open" to SyncDiagnosticValue.Flag(open))
            apply()
            notifyChange()
        }
    }

    /** A direct endpoint for a trusted peer (QR code or previous connection); bypasses multicast failure. */
    fun remember(endpoint: SyncEndpoint, pin: Sha256Hex) {
        lock.withLock { endpoints[pin] = endpoint }
    }

    // Policy application

    private fun allowed(): Set<SyncActivity> = if (networkAvailable) SyncLifecyclePolicy.allowed(st) else emptySet()

    private fun notifyChange() {
        onChange?.invoke(st, allowed())
    }

    private fun code(s: String) = SyncDiagnosticValue.Code(s)

    private fun log(event: String, vararg fields: Pair<String, SyncDiagnosticValue>) = diagnostics.record(event, *fields)

    private fun apply() {
        val allowed = allowed()
        if (SyncActivity.BROWSE in allowed && !browsing) {
            browsing = true
            try {
                discovery.browse(configuration.app) { discovered(it) }
                log("discovery", "browse" to SyncDiagnosticValue.Flag(true))
            } catch (e: Exception) {
                browsing = false
                log("discovery", "browse" to SyncDiagnosticValue.Flag(false), "error" to code("start_failed"))
            }
        } else if (SyncActivity.BROWSE !in allowed && browsing) {
            browsing = false
            discovery.stopBrowsing()
            services.clear()
            log("discovery", "browse" to SyncDiagnosticValue.Flag(false))
        }

        if (SyncActivity.ADVERTISE !in allowed || SyncActivity.LISTEN !in allowed) stopAdvertising()

        if (SyncActivity.LISTEN in allowed && !listening) {
            listening = true
            listenGeneration += 1
            val generation = listenGeneration
            val configured = configuration.listenPort
            val preferred = if (configured != 0) configured else lastPort ?: 0
            scope.launch {
                try {
                    val bound = try {
                        connector.listen(preferred, isAcceptable = { acceptable(it) }, accept = { incoming(it, generation) })
                    } catch (e: Exception) {
                        // The previous port is taken now: any free one.
                        if (preferred == configured) throw e
                        connector.listen(configured, isAcceptable = { acceptable(it) }, accept = { incoming(it, generation) })
                    }
                    listenStarted(generation, bound)
                } catch (e: Exception) {
                    listenFailed(generation)
                }
            }
        } else if (SyncActivity.LISTEN !in allowed && listening) {
            listening = false
            listenGeneration += 1
            port = null
            connector.stopListening()
            log("listener", "open" to SyncDiagnosticValue.Flag(false))
        }

        val p = port
        if (SyncActivity.ADVERTISE in allowed && SyncActivity.LISTEN in allowed && p != null && alias == null) startAdvertising(p)

        if (SyncActivity.EXCHANGE !in allowed) stopExchange()
    }

    private fun startAdvertising(port: Int) {
        val newAlias = "mochila-" + random.hex(12)
        try {
            discovery.advertise(newAlias, configuration.app, port)
            alias = newAlias
            log("discovery", "advertise" to SyncDiagnosticValue.Flag(true))
        } catch (e: Exception) {
            log("discovery", "advertise" to SyncDiagnosticValue.Flag(false), "error" to code("start_failed"))
        }
    }

    private fun stopAdvertising() {
        if (alias == null) return
        alias = null
        discovery.stopAdvertising()
        log("discovery", "advertise" to SyncDiagnosticValue.Flag(false))
    }

    private fun listenStarted(generation: Int, bound: Int) {
        lock.withLock {
            if (generation != listenGeneration || !listening) {
                if (!listening) connector.stopListening()
                return
            }
            port = bound
            lastPort = bound
            log("listener", "open" to SyncDiagnosticValue.Flag(true))
            apply()
            notifyChange()
        }
    }

    private fun listenFailed(generation: Int) {
        lock.withLock {
            if (generation != listenGeneration) return
            listening = false
            log("listener", "open" to SyncDiagnosticValue.Flag(false), "error" to code("start_failed"))
        }
    }

    private fun stopExchange() {
        debounceTimer?.cancel()
        debounceTimer = null
        var closed = 0L
        for (pin in peers.keys.toList()) {
            val p = peers.getValue(pin)
            p.connection?.let {
                it.cancel()
                closed += 1
            }
            p.retry?.cancel()
            peers[pin] = Peer()
        }
        if (closed > 0) log("exchange", "stopped" to SyncDiagnosticValue.Count(closed))
    }

    // Discovery

    private fun discovered(event: SyncDiscoveryEvent) {
        lock.withLock {
            if (!browsing) return
            when (event) {
                is SyncDiscoveryEvent.Found -> {
                    val s = event.service
                    if (s.app != configuration.app || s.v != 1L || s.alias == alias) return
                    services[s.alias] = s
                    log("discovery", "found" to SyncDiagnosticValue.Count(services.size.toLong()))
                    requestRounds(SyncRoundTrigger.DISCOVERY)
                }
                is SyncDiscoveryEvent.Lost -> {
                    services.remove(event.alias)
                    aliasPins.remove(event.alias)
                }
                is SyncDiscoveryEvent.Failed -> {
                    log("discovery", "failed" to SyncDiagnosticValue.Flag(true), "permission" to SyncDiagnosticValue.Flag(!event.permissionDenied))
                    if (event.permissionDenied) {
                        st = st.copy(networkPermission = false)
                        apply()
                        notifyChange()
                    }
                }
            }
        }
    }

    // Rounds

    private fun manualSync(peer: Sha256Hex?) {
        val trusted = trustedPins().toSet()
        if (!st.consent || !st.foreground) return
        if (st.paused) {
            if (peer == null || peer !in trusted) return
            if (!st.manualEncounter) {
                st = st.copy(manualEncounter = true)
                manualPeer = peer
                manualTimer = clock.schedule(configuration.manualTimeoutMillis) {
                    lock.withLock {
                        log("manual", "timeout" to SyncDiagnosticValue.Flag(true))
                        endManualEncounter(true)
                        notifyChange()
                    }
                }
                log("manual", "paused" to SyncDiagnosticValue.Flag(true), "peer" to SyncDiagnosticValue.Peer(peer))
                apply()
            }
            requestRound(peer, SyncRoundTrigger.MANUAL)
        } else {
            for (pin in peer?.let { listOf(it) } ?: trustedPins()) if (pin in trusted) requestRound(pin, SyncRoundTrigger.MANUAL)
        }
    }

    private fun endManualEncounter(apply: Boolean) {
        manualTimer?.cancel()
        manualTimer = null
        if (!st.manualEncounter) return
        st = st.copy(manualEncounter = false)
        manualPeer = null
        if (apply) apply()
    }

    private fun requestRounds(trigger: SyncRoundTrigger) {
        for (pin in trustedPins()) requestRound(pin, trigger)
    }

    private fun inManualEncounter(pin: Sha256Hex) = st.manualEncounter && pin == manualPeer

    private fun requestRound(pin: Sha256Hex, requested: SyncRoundTrigger) {
        if (SyncActivity.EXCHANGE !in allowed()) return
        // An open pairing window advertises and listens while paused, but never lifts the pause for trusted peers.
        if (st.paused && !inManualEncounter(pin)) return
        val trigger = if (inManualEncounter(pin)) SyncRoundTrigger.MANUAL else requested
        val p = peers.getOrPut(pin) { Peer() }
        val quiet = p.lastSuccess?.let { clock.nowMillis - it < configuration.discoveryQuietMillis } ?: false
        if (requested == SyncRoundTrigger.DISCOVERY && quiet && !inManualEncounter(pin)) {
            log("skipped", "peer" to SyncDiagnosticValue.Peer(pin), "trigger" to code(requested.wire))
            return
        }
        if (p.connection != null) {
            if (p.pending == null || trigger == SyncRoundTrigger.MANUAL) p.pending = trigger
            return
        }
        if (trigger != SyncRoundTrigger.MANUAL && trigger != SyncRoundTrigger.RETRY && clock.nowMillis < p.notBefore) {
            // Backing off: the retry timer runs the round; make sure there is one. The retry itself always runs.
            if (p.retry == null) {
                p.retry = clock.schedule(p.notBefore - clock.nowMillis) { lock.withLock { requestRound(pin, SyncRoundTrigger.RETRY) } }
            }
            log("deferred", "peer" to SyncDiagnosticValue.Peer(pin), "trigger" to code(trigger.wire))
            return
        }
        val candidates = candidates(pin)
        if (candidates.isEmpty()) return
        val known = candidates.indices.filter { i ->
            candidates[i].first?.let { aliasPins[it] == pin } ?: false || candidates[i].second == endpoints[pin]
        }.toSet()
        p.retry?.cancel()
        p.retry = null
        p.pending = null
        nextConnection += 1
        val connection = Connection(nextConnection, outgoing = true)
        p.connection = connection
        log(
            "round", "peer" to SyncDiagnosticValue.Peer(pin), "trigger" to code(trigger.wire), "dir" to code("out"),
            "candidates" to SyncDiagnosticValue.Count(candidates.size.toLong()),
        )
        connection.job = scope.launch {
            var transport: SyncTransport? = null
            var via: Pair<String?, SyncEndpoint>? = null
            var reached = false
            var keyChanged = false
            for ((i, candidate) in candidates.withIndex()) {
                if (connection.cancelled) break
                try {
                    transport = connector.connect(candidate.second, pin)
                    via = candidate
                    break
                } catch (e: SyncTransportException.UntrustedPeer) {
                    // Another device's service is not a failure of this peer; this peer's own endpoint is.
                    if (i in known) keyChanged = true
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    reached = true
                }
            }
            if (transport == null || via == null) {
                if (keyChanged) markKeyChanged(pin)
                finished(connection, pin, if (reached || keyChanged) Outcome.FAILURE else Outcome.NOT_FOUND)
                return@launch
            }
            if (!attach(transport, connection, pin, via.first, via.second)) {
                transport.close()
                return@launch
            }
            var outcome = Outcome.SUCCESS
            try {
                runner.runRound(pin, transport, trigger)
            } catch (e: kotlinx.coroutines.CancellationException) {
                outcome = Outcome.FAILURE
            } catch (e: Exception) {
                outcome = Outcome.FAILURE
            }
            transport.close()
            finished(connection, pin, outcome)
        }
    }

    private fun candidates(pin: Sha256Hex): List<Pair<String?, SyncEndpoint>> {
        val out = mutableListOf<Pair<String?, SyncEndpoint>>()
        for ((a, s) in services) if (aliasPins[a] == pin) out += a to s.endpoint
        endpoints[pin]?.let { e -> if (out.none { it.second == e }) out += null to e }
        for ((a, s) in services) if (aliasPins[a] == null && out.none { it.second == s.endpoint }) out += a to s.endpoint
        return out
    }

    private fun attach(transport: SyncTransport, connection: Connection, pin: Sha256Hex, alias: String?, endpoint: SyncEndpoint): Boolean =
        lock.withLock {
            if (connection.cancelled || peers[pin]?.connection !== connection) return false
            connection.transport = transport
            if (alias != null) aliasPins[alias] = pin
            endpoints[pin] = endpoint
            true
        }

    private fun markKeyChanged(pin: Sha256Hex) {
        lock.withLock {
            val p = peers[pin] ?: return
            if (p.keyChanged) return
            p.keyChanged = true
            log("key", "peer" to SyncDiagnosticValue.Peer(pin), "changed" to SyncDiagnosticValue.Flag(true))
            notifyChange()
        }
    }

    private fun finished(connection: Connection, pin: Sha256Hex, outcome: Outcome) {
        lock.withLock {
            val p = peers[pin] ?: return
            if (p.connection !== connection) return
            p.connection = null
            val reachChanged = p.reached != (outcome == Outcome.SUCCESS)
            p.reached = outcome == Outcome.SUCCESS
            when (outcome) {
                Outcome.SUCCESS -> {
                    p.failures = 0
                    p.notBefore = 0
                    p.lastSuccess = clock.nowMillis
                    p.keyChanged = false
                }
                Outcome.FAILURE -> {
                    p.failures += 1
                    val delay = configuration.backoff.delayMillis(p.failures, random.unit())
                    p.notBefore = clock.nowMillis + delay
                    p.retry?.cancel()
                    p.retry = clock.schedule(delay) { lock.withLock { requestRound(pin, SyncRoundTrigger.RETRY) } }
                }
                Outcome.NOT_FOUND -> {}
            }
            val pending = p.pending
            p.pending = null
            log(
                "round", "peer" to SyncDiagnosticValue.Peer(pin), "dir" to code(if (connection.outgoing) "out" else "in"),
                "outcome" to code(outcome.name.lowercase()), "failures" to SyncDiagnosticValue.Count(p.failures.toLong()),
            )
            // Only a successful round is the encounter. A failed dial is not: the peer may have kept its own doomed
            // outgoing connection (lower pin) while this side was still closed to it. Inside the encounter the backoff
            // retry redials as the manual round until it succeeds or the manual timeout ends the encounter.
            if (inManualEncounter(pin) && outcome == Outcome.SUCCESS) {
                endManualEncounter(true)
                notifyChange()
            } else {
                if (reachChanged) notifyChange() // «Sin conexión» appears or clears
                if (pending != null && (outcome == Outcome.SUCCESS || pending == SyncRoundTrigger.MANUAL)) requestRound(pin, pending)
            }
        }
    }

    // Incoming

    private fun acceptable(pin: Sha256Hex): Boolean = lock.withLock {
        SyncActivity.LISTEN in allowed() && (st.pairing || pin in trustedPins())
    }

    private fun incoming(transport: SyncTransport, generation: Int) {
        lock.withLock {
            val pin = transport.peerPin
            if (generation != listenGeneration || !listening || SyncActivity.LISTEN !in allowed()) return transport.close()
            if (pin !in trustedPins()) {
                val pairing = onUntrustedConnection
                if (st.pairing && pairing != null) pairing(transport) else transport.close()
                return
            }
            // A pairing window never opens exchange with trusted peers while paused.
            if (SyncActivity.EXCHANGE !in allowed()) return transport.close()
            if (st.paused && !inManualEncounter(pin)) return transport.close()
            val p = peers.getOrPut(pin) { Peer() }
            // Rounds are serialized per pair (Swift twin documents why): the new round waits for the replaced one.
            var previous: Job? = null
            p.connection?.let { existing ->
                // Outgoing against incoming: the lower pin's connection wins. Two incoming: the newer one replaces the
                // older (Swift twin documents why).
                if (existing.outgoing && keepsOutgoing(localPin, pin)) {
                    log("duplicate", "peer" to SyncDiagnosticValue.Peer(pin), "kept" to code("out"))
                    return transport.close()
                }
                log("duplicate", "peer" to SyncDiagnosticValue.Peer(pin), "kept" to code(if (existing.outgoing) "in" else "newer"))
                existing.cancel()
                previous = existing.job
            }
            p.retry?.cancel()
            p.retry = null
            nextConnection += 1
            val connection = Connection(nextConnection, outgoing = false)
            connection.transport = transport
            p.connection = connection
            log("round", "peer" to SyncDiagnosticValue.Peer(pin), "trigger" to code(SyncRoundTrigger.INCOMING.wire), "dir" to code("in"))
            val waitFor = previous
            connection.job = scope.launch {
                var outcome = Outcome.SUCCESS
                try {
                    waitFor?.join()
                    runner.runRound(pin, transport, SyncRoundTrigger.INCOMING)
                } catch (e: Exception) {
                    outcome = Outcome.FAILURE
                }
                transport.close()
                finished(connection, pin, outcome)
            }
        }
    }

    companion object {
        /** For simultaneous connections between the same pair, keep the one initiated by the lower pin. */
        fun keepsOutgoing(localPin: Sha256Hex, peerPin: Sha256Hex) = localPin < peerPin
    }
}
