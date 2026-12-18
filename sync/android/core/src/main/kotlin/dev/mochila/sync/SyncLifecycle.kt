package dev.mochila.sync

/** A `_mochila._tcp` service seen on the LAN. TXT holds only `v` and `app`; the name is a rotating random alias. */
data class SyncDiscoveredService(val alias: String, val v: Long, val app: String, val endpoint: SyncEndpoint)

sealed interface SyncDiscoveryEvent {
    data class Found(val service: SyncDiscoveredService) : SyncDiscoveryEvent
    data class Lost(val alias: String) : SyncDiscoveryEvent
    data class Failed(val permissionDenied: Boolean) : SyncDiscoveryEvent
}

/** DNS-SD advertise and browse (owner: T4; NsdManager in :android). Called only while the policy allows it. */
interface SyncDiscovery {
    fun advertise(alias: String, app: String, port: Int)
    fun stopAdvertising()
    fun browse(app: String, events: (SyncDiscoveryEvent) -> Unit)
    fun stopBrowsing()

    companion object {
        const val SERVICE_TYPE = "_mochila._tcp"
    }
}

/** Inputs to the consent and lifecycle policy (RFC «Consent and lifecycle»). */
data class SyncLifecycleState(
    val consent: Boolean = false,
    val paused: Boolean = false,
    val foreground: Boolean = false,
    /** The OS local-network permission; null while unknown. */
    val networkPermission: Boolean? = null,
    val pairing: Boolean = false,
    val manualEncounter: Boolean = false,
)

/** What the device may do right now. */
enum class SyncActivity { BROWSE, ADVERTISE, LISTEN, EXCHANGE }

/** The pure consent policy; pinned by ContractTest and the Swift ContractTests. */
object SyncLifecyclePolicy {
    val ALL: Set<SyncActivity> = SyncActivity.entries.toSet()

    fun allowed(s: SyncLifecycleState): Set<SyncActivity> {
        if (!s.consent || !s.foreground || s.networkPermission == false) return emptySet()
        if (!s.paused) return ALL
        // A pairing window only lets the new device reach this one; it never lifts the pause for exchange.
        val a = if (s.manualEncounter) mutableSetOf(SyncActivity.BROWSE, SyncActivity.LISTEN, SyncActivity.EXCHANGE) else mutableSetOf()
        // Browsing too: in code pairing the lower pin dials a discovered service (Swift twin documents it).
        if (s.pairing) a += setOf(SyncActivity.BROWSE, SyncActivity.ADVERTISE, SyncActivity.LISTEN)
        return a
    }
}

/** Host events that drive rounds and the policy. */
sealed interface SyncLifecycleEvent {
    data object Foreground : SyncLifecycleEvent
    data object Background : SyncLifecycleEvent
    data class NetworkPermission(val granted: Boolean) : SyncLifecycleEvent
    data class NetworkChanged(val available: Boolean) : SyncLifecycleEvent
    data object DurableWrite : SyncLifecycleEvent
    data class ManualSync(val peer: Sha256Hex?) : SyncLifecycleEvent
}

/** Owns discovery, the listener and round scheduling for one app (engine side: T2; wired by T7/T8). */
interface SyncLifecycleController {
    val state: SyncLifecycleState
    val activity: Set<SyncActivity>
    fun handle(event: SyncLifecycleEvent)
    fun setConsent(granted: Boolean)
    fun setPaused(paused: Boolean)
}
