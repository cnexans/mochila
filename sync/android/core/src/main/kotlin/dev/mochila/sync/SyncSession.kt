package dev.mochila.sync

import java.io.File

/** Fixed parameters of one session. Swift twin: `SyncSessionConfiguration`. */
data class SyncSessionConfiguration(
    val app: String,
    val adapterVersion: Long = 1,
    val features: List<String> = emptyList(),
    val maxObjectBytes: Long = 1L shl 31,
    val idleTimeoutMillis: Long = 120_000,
    val historyBudget: Int = SyncRevisionGraph.MAX_REVISIONS_PER_ROUND,
    val manual: Boolean = false,
)

enum class SyncSessionPhase(override val wire: String) : WireEnum {
    NEGOTIATE("negotiate"), SELECT("select"), COMPARE("compare"), PLAN("plan"), CAPACITY("capacity"),
    TRANSFER("transfer"), APPLY("apply"), FINISH("finish"),
}

/** A scope proposal awaiting this device's decision. */
data class SyncScopeProposal(
    val peer: Sha256Hex,
    val epoch: WireUuid,
    val incoming: List<SyncMessage.RootEntry>,
    val outgoing: List<SyncMessage.RootEntry>,
    val recursive: Map<WireUuid, Boolean>,
)

/** Observable progress and outcomes (the plan, transfer, apply, review and delete hooks). IDs only. */
sealed interface SyncSessionEvent {
    data class Phase(val phase: SyncSessionPhase) : SyncSessionEvent
    data class Planned(val plan: WireUuid, val doc: WireUuid, val direction: SyncPlanDirection, val mode: SyncPlanMode, val bytes: Long) : SyncSessionEvent
    data class Capacity(val local: SyncCapacityEstimate, val remote: SyncMessage.Capacity) : SyncSessionEvent
    data class Transferred(val plan: WireUuid, val bytes: Long, val of: Long) : SyncSessionEvent
    data class Outcome(val plan: WireUuid, val doc: WireUuid, val direction: SyncPlanDirection, val outcome: SyncReceiptOutcome) : SyncSessionEvent
    data class ReviewOpened(val review: WireUuid, val doc: WireUuid) : SyncSessionEvent
    data class Trashed(val doc: WireUuid) : SyncSessionEvent
    data class ScopeChanged(val epoch: WireUuid, val state: SyncScopeState) : SyncSessionEvent
    data class Error(val code: SyncErrorCode, val plan: WireUuid?) : SyncSessionEvent
}

/** Decisions the session needs from the app. */
interface SyncSessionHooks {
    suspend fun decide(proposal: SyncScopeProposal): Boolean
    fun event(event: SyncSessionEvent)
}

/** How a session ended. */
data class SyncSessionSummary(
    val end: End,
    val sent: Map<WireUuid, SyncReceiptOutcome> = emptyMap(),
    val received: Map<WireUuid, SyncReceiptOutcome> = emptyMap(),
    val bytesIn: Long = 0,
    val bytesOut: Long = 0,
) {
    sealed interface End {
        data object Done : End
        data object Cancelled : End
        data object TimedOut : End
        data class Error(val code: SyncErrorCode) : End
        data class Transport(val reason: String) : End
    }
}

/** Everything a session engine runs against. */
class SyncSessionContext(
    val configuration: SyncSessionConfiguration,
    val store: SyncStore,
    val adapter: SyncAdapter,
    val estimator: SyncCapacityEstimator,
    val freeSpace: SyncFreeSpaceProvider,
    val hooks: SyncSessionHooks,
    val stagingDirectory: File,
)

/** The session state machine (owner: T2). One instance runs one session over one transport. */
interface SyncSessionEngine {
    suspend fun run(transport: SyncTransport): SyncSessionSummary
    fun cancel()
}

/** Compile-only stub until T2 lands the engine; T2 replaces the body, keeping the constructor. */
class SyncSession(val context: SyncSessionContext) : SyncSessionEngine {
    override suspend fun run(transport: SyncTransport): SyncSessionSummary {
        transport.close()
        return SyncSessionSummary(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL))
    }

    override fun cancel() {}
}
