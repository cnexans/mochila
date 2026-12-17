package dev.mochila.sync

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * A scripted [SyncService] for UI work, previews and tests; twin of the Swift `FakeSyncService` with the same scenarios
 * (Swift camelCase names in UPPER_SNAKE), IDs, sizes and clock. The fake peer approves immediately.
 */
class FakeSyncService(val scenario: Scenario, val app: String = "libreta") : SyncService {
    enum class Scenario {
        OFF, PERMISSION_DENIED, NO_DEVICES, PAIRING_QR, PAIRING_CODE, PROPOSAL_EMPTY,
        /** The PRD storage case: 60 MB free, 50 MB download, 70 MB peak. */
        PROPOSAL_NO_SPACE,
        PROPOSAL_READY, SYNCING, UP_TO_DATE, PAUSED, UNREACHABLE, REVIEW_WAITING, REVIEW_READY, TRASH, UNSUPPORTED_TYPE,
        /** Up to date, with item 12 (a child document or board) outside this device's selection. */
        OUT_OF_SELECTION,
        /** Up to date, with item 12 moved out of the pair's selection on the iPad: a detached local copy. */
        SCOPE_EXIT,
        /** Just paired as the scanner: the iPad chooses what to sync and this device waits for its proposal. */
        AWAITING_PROPOSAL,
        /** The iPad's proposal, approved there, waiting for this device's read-only «Aprobar» / «Rechazar». */
        PROPOSAL_FROM_PEER,
    }

    private val flow = MutableStateFlow(state(scenario, app))
    override val state: StateFlow<SyncServiceState> = flow.asStateFlow()
    private val recorded = mutableListOf<SyncServiceAction>()
    val actions: List<SyncServiceAction> get() = recorded.toList()
    /** The last approved selection per pair, so «Editar» starts from it. */
    private val approved = mutableMapOf<Sha256Hex, SyncProposalState>()

    override suspend fun perform(action: SyncServiceAction) {
        recorded += action
        var s = flow.value
        s = when (action) {
            is SyncServiceAction.SetEnabled -> s.copy(consent = if (action.enabled) SyncConsentState.ON else SyncConsentState.OFF)
            is SyncServiceAction.SetPaused -> s.copy(paused = action.paused)
            is SyncServiceAction.SyncNow -> s.copy(devices = s.devices.map {
                if (action.peer == null || it.pin == action.peer) it.copy(status = SyncDeviceSummary.Status.UpToDate, lastContactMillis = NOW) else it
            })
            is SyncServiceAction.StartPairing -> s.copy(pairing = when (action.method) {
                SyncPairingMethod.ShowQr -> SyncPairingState.ShowingQr("mochila-sync:fake", NOW + 120_000)
                is SyncPairingMethod.ScannedQr -> SyncPairingState.AwaitingPeer("iPad")
                SyncPairingMethod.Code -> SyncPairingState.ComparingCode(SyncSasCode.parse("482913")!!, "iPad")
            })
            is SyncServiceAction.ConfirmCode -> if (action.matches) {
                val d = device(SyncDeviceSummary.Status.NoSelection, 0)
                s.copy(
                    pairing = SyncPairingState.Paired(d),
                    devices = s.devices.filter { it.pin != d.pin } + d,
                    proposals = s.proposals.filter { it.peer != d.pin } + proposal(app, false, 5000),
                )
            } else {
                s.copy(pairing = SyncPairingState.Failed(SyncUserError(uuid(93), SyncUserError.Code.CODE_MISMATCH)))
            }
            SyncServiceAction.CancelPairing -> s.copy(pairing = SyncPairingState.Idle)
            is SyncServiceAction.ToggleSelection -> s.copy(proposals = s.proposals.map { p ->
                if (p.peer != action.peer) return@map p
                fun flip(items: List<SyncSelectionItem>) = items.map { if (it.id == action.item) it.copy(selected = !it.selected) else it }
                val next = if (action.incoming) p.copy(incoming = flip(p.incoming)) else p.copy(outgoing = flip(p.outgoing))
                recompute(next, p.local?.freeMB ?: 5000)
            })
            is SyncServiceAction.ApproveSelection -> {
                val p = s.proposals.firstOrNull { it.peer == action.peer }
                if (p == null || !p.canApprove) s else {
                    val count = (p.incoming + p.outgoing).count { it.selected && it.kind == SyncRootKind.DOCUMENT }
                    approved[action.peer] = p
                    val granted = p.incoming.filter { it.selected }.map { it.id }.toSet()
                    s.copy(
                        outOfSelection = s.outOfSelection.filterKeys { it !in granted },
                        proposals = s.proposals - p,
                        devices = s.devices.map {
                            if (it.pin == action.peer) it.copy(status = SyncDeviceSummary.Status.UpToDate, documents = count, lastContactMillis = NOW) else it
                        },
                    )
                }
            }
            is SyncServiceAction.CancelSelection -> s.copy(proposals = s.proposals.filter { it.peer != action.peer })
            is SyncServiceAction.RevokeAll -> s.copy(devices = s.devices.map {
                if (it.pin == action.peer) it.copy(status = SyncDeviceSummary.Status.NoSelection, documents = 0) else it
            })
            is SyncServiceAction.Forget -> s.also { approved.remove(action.peer) }.copy(
                devices = s.devices.filter { it.pin != action.peer },
                proposals = s.proposals.filter { it.peer != action.peer },
            )
            is SyncServiceAction.ResolveReview -> s.copy(reviews = s.reviews.filterNot { it.id == action.id && !it.waiting })
            is SyncServiceAction.Restore -> s.copy(trash = s.trash.filter { it.doc != action.doc })
            is SyncServiceAction.DismissError -> s.copy(
                errors = s.errors.filter { it.id != action.id },
                detached = s.detached.filter { it.id != action.id },
            )
            is SyncServiceAction.EditSelection -> {
                val d = s.devices.firstOrNull { it.pin == action.peer }
                val s = s.copy(awaitingProposal = s.awaitingProposal - action.peer)
                if (d == null || s.proposals.any { it.peer == action.peer }) s else {
                    var p = (approved[action.peer] ?: proposal(app, false, 5000)).copy(peerName = d.name)
                    if (approved[action.peer] == null && action.peer in s.outOfSelection.values) {
                        // The OUT_OF_SELECTION scenario keeps only item 11.
                        p = recompute(p.copy(incoming = p.incoming.mapIndexed { i, it -> if (i == 1) it.copy(selected = true) else it }), 5000)
                    }
                    s.copy(proposals = s.proposals + p)
                }
            }
            is SyncServiceAction.SetDuplicateLink -> s.copy(proposals = s.proposals.map {
                if (it.peer != action.peer) it else it.copy(linked = if (action.link) it.linked + action.remote else it.linked - action.remote)
            })
            is SyncServiceAction.CancelSync -> s.copy(devices = s.devices.map {
                if (it.pin == action.peer && it.status is SyncDeviceSummary.Status.Syncing) {
                    it.copy(status = SyncDeviceSummary.Status.Pending(maxOf(1, it.documents)))
                } else it
            })
        }
        flow.value = s
    }

    companion object {
        /** Fixed clock: 2026-12-15 12:00:00 UTC. */
        const val NOW = 1_797_336_000_000L
        const val MB = 1_000_000L

        fun uuid(n: Int) = WireUuid("00000000-0000-4000-8000-%012d".format(n))
        fun pin(n: Int) = Sha256Hex("%02d".format(n % 100).repeat(32))

        val IPAD = pin(1)
        val ANDROID = pin(2)

        /** Item titles per app; the folder (or parent board) is item 10, its documents 11–12, a top-level document 13. */
        fun items(app: String, selected: Boolean): List<SyncSelectionItem> {
            val t = if (app == "lienzo") listOf("Tesis", "Capítulo 1", "Bibliografía", "Ideas sueltas")
            else listOf("Primer cuatrimestre", "Física I", "Álgebra", "Diario")
            return listOf(
                SyncSelectionItem(uuid(10), SyncRootKind.FOLDER, t[0], null, 0, selected),
                SyncSelectionItem(uuid(11), SyncRootKind.DOCUMENT, t[1], uuid(10), 30 * MB, selected),
                SyncSelectionItem(uuid(12), SyncRootKind.DOCUMENT, t[2], uuid(10), 15 * MB, selected),
                SyncSelectionItem(uuid(13), SyncRootKind.DOCUMENT, t[3], null, 5 * MB, selected),
            )
        }

        fun device(status: SyncDeviceSummary.Status, documents: Int = 3) =
            SyncDeviceSummary(IPAD, "iPad", SyncPlatform.IPAD, status, NOW - 3_600_000, documents)

        fun proposal(app: String, selected: Boolean, freeMB: Long) =
            recompute(SyncProposalState(IPAD, "iPad", emptyList(), items(app, selected), null, null, false, false), freeMB)

        /** Download is the selected incoming bytes; peak adds 20 MB of scratch when anything is selected. */
        fun recompute(p: SyncProposalState, freeMB: Long): SyncProposalState {
            val down = p.incoming.filter { it.selected }.sumOf { it.bytes } / MB
            val up = p.outgoing.filter { it.selected }.sumOf { it.bytes } / MB
            val peak = if (down == 0L) 0 else down + 20
            val remotePeak = if (up == 0L) 0 else up + 20
            return p.copy(
                local = SyncCapacitySummary("Este dispositivo", down, peak, freeMB, peak <= freeMB),
                remote = SyncCapacitySummary("iPad", up, remotePeak, 1000, remotePeak <= 1000),
            )
        }

        fun state(scenario: Scenario, app: String): SyncServiceState {
            val s = SyncServiceState(consent = SyncConsentState.ON)
            val up = device(SyncDeviceSummary.Status.UpToDate)
            return when (scenario) {
                Scenario.OFF -> s.copy(consent = SyncConsentState.OFF)
                Scenario.PERMISSION_DENIED -> s.copy(
                    consent = SyncConsentState.PERMISSION_DENIED,
                    errors = listOf(SyncUserError(uuid(90), SyncUserError.Code.PERMISSION_DENIED)),
                )
                Scenario.NO_DEVICES -> s
                Scenario.PAIRING_QR -> s.copy(pairing = SyncPairingState.ShowingQr("mochila-sync:fake", NOW + 120_000))
                Scenario.PAIRING_CODE -> s.copy(pairing = SyncPairingState.ComparingCode(SyncSasCode.parse("482913")!!, "iPad"))
                Scenario.PROPOSAL_EMPTY -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.NoSelection, 0)),
                    proposals = listOf(proposal(app, false, 5000)),
                )
                Scenario.PROPOSAL_NO_SPACE -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.AwaitingApproval, 0)),
                    proposals = listOf(proposal(app, true, 60)),
                )
                Scenario.PROPOSAL_READY -> {
                    val p = proposal(app, true, 5000)
                    val reduced = p.copy(incoming = p.incoming.mapIndexed { i, it -> if (i == 3) it.copy(selected = false) else it })
                    s.copy(devices = listOf(device(SyncDeviceSummary.Status.AwaitingApproval, 0)), proposals = listOf(recompute(reduced, 5000)))
                }
                Scenario.SYNCING -> s.copy(devices = listOf(device(SyncDeviceSummary.Status.Syncing(12 * MB, 50 * MB))))
                Scenario.UP_TO_DATE -> s.copy(devices = listOf(up), synced = (10..13).map { uuid(it) }.toSet())
                Scenario.PAUSED -> s.copy(paused = true, devices = listOf(device(SyncDeviceSummary.Status.Pending(2))))
                Scenario.UNREACHABLE -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.Unreachable)),
                    errors = listOf(SyncUserError(uuid(91), SyncUserError.Code.NETWORK_ISOLATED, IPAD)),
                )
                Scenario.REVIEW_WAITING, Scenario.REVIEW_READY -> s.copy(
                    devices = listOf(up),
                    reviews = listOf(
                        SyncReviewItem(
                            uuid(30), uuid(11), items(app, true)[1].title, "iPad", scenario == Scenario.REVIEW_WAITING,
                            "Editado en este dispositivo", "Editado en iPad", NOW - 1_680_000, NOW - 1_320_000,
                        ),
                    ),
                )
                Scenario.TRASH -> s.copy(
                    devices = listOf(up),
                    trash = listOf(SyncTrashItem(uuid(12), items(app, true)[2].title, "iPad", NOW - 86_400_000, NOW + 29 * 86_400_000L, 1)),
                )
                Scenario.UNSUPPORTED_TYPE -> s.copy(
                    devices = listOf(
                        device(
                            SyncDeviceSummary.Status.Error(
                                SyncUserError(
                                    uuid(92), SyncUserError.Code.UNSUPPORTED_TYPE, IPAD,
                                    document = items(app, true)[1].title, pendingType = "imagen v2",
                                ),
                            ),
                        ),
                    ),
                )
                Scenario.OUT_OF_SELECTION -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.UpToDate, 1)),
                    outOfSelection = mapOf(uuid(12) to IPAD),
                )
                Scenario.SCOPE_EXIT -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.UpToDate, 2)),
                    detached = listOf(SyncDetachedItem(uuid(94), uuid(12), items(app, true)[2].title, "iPad")),
                )
                Scenario.AWAITING_PROPOSAL -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.NoSelection, 0)),
                    awaitingProposal = setOf(IPAD),
                )
                Scenario.PROPOSAL_FROM_PEER -> s.copy(
                    devices = listOf(device(SyncDeviceSummary.Status.NoSelection, 0)),
                    proposals = listOf(proposal(app, true, 5000).copy(approvedRemotely = true)),
                )
            }
        }
    }
}
