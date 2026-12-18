import Foundation
@testable import MochilaSyncCore
import XCTest

/// Pins the small amount of behavior that ships with the frozen interfaces; ContractTest.kt mirrors it.
final class ContractTests: XCTestCase {
    func testLifecyclePolicyIsSilentWithoutConsentForegroundOrPermission() {
        XCTAssertEqual(SyncLifecyclePolicy.allowed(SyncLifecycleState()), [])
        XCTAssertEqual(SyncLifecyclePolicy.allowed(SyncLifecycleState(consent: true, foreground: false)), [])
        XCTAssertEqual(SyncLifecyclePolicy.allowed(SyncLifecycleState(consent: true, foreground: true,
                                                                      networkPermission: false)), [])
        XCTAssertEqual(SyncLifecyclePolicy.allowed(SyncLifecycleState(consent: true, foreground: true)), .all)
    }

    func testPauseAllowsOnlyAManualEncounterOrPairing() {
        let paused = SyncLifecycleState(consent: true, paused: true, foreground: true, networkPermission: true)
        XCTAssertEqual(SyncLifecyclePolicy.allowed(paused), [])
        var manual = paused
        manual.manualEncounter = true
        XCTAssertEqual(SyncLifecyclePolicy.allowed(manual), [.browse, .listen, .exchange])
        var pairing = paused
        pairing.pairing = true
        XCTAssertEqual(SyncLifecyclePolicy.allowed(pairing), [.browse, .advertise, .listen], "pairing never lifts the pause for exchange")
    }

    func testCapacityRoundsCostsUpAndFreeSpaceDown() {
        let e = SyncCapacityEstimate(downloadBytes: 50_000_001, peakBytes: 70_000_000, freeBytes: 60_999_999,
                                     measured: true)
        let c = e.capacity(epoch: WireUUID("00000000-0000-4000-8000-000000000001")!)
        XCTAssertEqual([c.downloadMB, c.peakMB, c.freeMB], [51, 70, 60])
        XCTAssertFalse(c.ready)
        XCTAssertEqual(e.deficitBytes, 9_000_001)
        XCTAssertEqual(SyncCapacityEstimate.megabytesUp(0), 0)
        XCTAssertFalse(SyncCapacityEstimate(downloadBytes: 0, peakBytes: 0, freeBytes: 1, measured: false).ready)
    }

    func testSASCodeAcceptsSixDigitsOnly() {
        XCTAssertEqual(SyncSASCode("482913")?.description, "482 913")
        XCTAssertNil(SyncSASCode("48291"))
        XCTAssertNil(SyncSASCode("48291a"))
        XCTAssertNil(SyncSASCode("４８２９１３"))
    }

    func testMemoryTransportDeliversFramesInOrderAndEndsOnClose() async throws {
        let (a, b) = SyncMemoryTransport.pair(initiatorPin: FakeSyncService.pin(1), responderPin: FakeSyncService.pin(2))
        XCTAssertEqual(a.role, .initiator)
        XCTAssertEqual(b.peerPin, FakeSyncService.pin(1))
        try await a.send(SyncFrame(kind: .binary, body: Data([1])))
        try await a.send(SyncFrame(kind: .binary, body: Data([2])))
        let first = try await b.receive()
        let second = try await b.receive()
        XCTAssertEqual(first?.body, Data([1]))
        XCTAssertEqual(second?.body, Data([2]))
        a.close()
        let end = try await b.receive()
        XCTAssertNil(end)
        do {
            try await a.send(SyncFrame(kind: .binary, body: Data([3])))
            XCTFail("send after close")
        } catch {
            XCTAssertEqual(error as? SyncTransportError, .closed)
        }
    }

    func testUserErrorsCarrySpanishDefaults() {
        for code in SyncUserError.Code.allCases {
            XCTAssertFalse(code.defaultMessage.isEmpty)
        }
        XCTAssertEqual(SyncUserError.Code.unsupportedType.defaultMessage.prefix(10), "Actualizá ")
    }

    @MainActor
    func testEveryFakeScenarioBuilds() {
        for scenario in SyncFakeScenario.allCases {
            _ = FakeSyncService(scenario: scenario, app: "lienzo")
        }
        XCTAssertEqual(FakeSyncService(scenario: .off).state.consent, .off)
    }

    @MainActor
    func testFakeNoSpaceScenarioMatchesThePRDAndUnblocksWhenReduced() async {
        let fake = FakeSyncService(scenario: .proposalNoSpace)
        let p = fake.state.proposals[0]
        XCTAssertEqual(p.local, SyncCapacitySummary(deviceName: "Este dispositivo", downloadMB: 50, peakMB: 70,
                                                    freeMB: 60, ready: false))
        XCTAssertEqual(p.local?.deficitMB, 10)
        XCTAssertFalse(p.canApprove)
        await fake.perform(.approveSelection(peer: FakeSyncService.ipad))
        XCTAssertEqual(fake.state.proposals.count, 1)
        await fake.perform(.toggleSelection(peer: FakeSyncService.ipad, item: FakeSyncService.uuid(13), incoming: true))
        await fake.perform(.toggleSelection(peer: FakeSyncService.ipad, item: FakeSyncService.uuid(12), incoming: true))
        XCTAssertEqual(fake.state.proposals[0].local?.peakMB, 50)
        XCTAssertTrue(fake.state.proposals[0].canApprove)
        await fake.perform(.approveSelection(peer: FakeSyncService.ipad))
        XCTAssertTrue(fake.state.proposals.isEmpty)
        XCTAssertEqual(fake.state.devices[0].status, .upToDate)
        XCTAssertEqual(fake.state.devices[0].documents, 1)
        XCTAssertEqual(fake.actions.count, 4)
    }

    @MainActor
    func testFakePairingByCode() async {
        let fake = FakeSyncService(scenario: .noDevices)
        await fake.perform(.startPairing(.code))
        XCTAssertEqual(fake.state.pairing, .comparingCode(code: SyncSASCode("482913")!, peerName: "iPad"))
        await fake.perform(.confirmCode(false))
        guard case .failed(let error) = fake.state.pairing else { return XCTFail("\(fake.state.pairing)") }
        XCTAssertEqual(error.code, .codeMismatch)
        await fake.perform(.startPairing(.code))
        await fake.perform(.confirmCode(true))
        XCTAssertEqual(fake.state.devices.map(\.name), ["iPad"])
        XCTAssertEqual(fake.state.proposals.first?.incoming.filter(\.selected), [])
    }

    @MainActor
    func testFakeEditsCancelsAndExtendsTheSelection() async {
        let ipad = FakeSyncService.ipad
        let fake = FakeSyncService(scenario: .outOfSelection, app: "lienzo")
        XCTAssertEqual(fake.state.outOfSelection, [FakeSyncService.uuid(12): ipad])
        await fake.perform(.editSelection(peer: ipad))
        XCTAssertEqual(fake.state.proposals.first?.incoming.filter(\.selected).map(\.id), [FakeSyncService.uuid(11)])
        await fake.perform(.toggleSelection(peer: ipad, item: FakeSyncService.uuid(12), incoming: true))
        await fake.perform(.approveSelection(peer: ipad))
        XCTAssertEqual(fake.state.outOfSelection, [:])
        XCTAssertEqual(fake.state.devices.first?.documents, 2)
        // «Editar» starts from the approved selection.
        await fake.perform(.editSelection(peer: ipad))
        XCTAssertEqual(fake.state.proposals.first?.incoming.filter(\.selected).map(\.id),
                       [FakeSyncService.uuid(11), FakeSyncService.uuid(12)])

        let syncing = FakeSyncService(scenario: .syncing)
        await syncing.perform(.cancelSync(peer: ipad))
        XCTAssertEqual(syncing.state.devices.first?.status, .pending(documents: 3))
    }

    @MainActor
    func testReviewTrashCompatibilityAndScopeExitScenarios() async {
        let review = FakeSyncService(scenario: .reviewReady).state.reviews[0]
        XCTAssertEqual(review.localEditedAt, FakeSyncService.now.addingTimeInterval(-1680))
        XCTAssertEqual(review.remoteEditedAt, FakeSyncService.now.addingTimeInterval(-1320))
        guard case .error(let e) = FakeSyncService(scenario: .unsupportedType, app: "lienzo").state.devices[0].status
        else { return XCTFail("unsupportedType has an error status") }
        XCTAssertEqual(e.document, "Capítulo 1")
        XCTAssertEqual(e.pendingType, "imagen v2")
        XCTAssertNil(SyncUserError(code: .noSpace).document)
        XCTAssertEqual(FakeSyncService(scenario: .upToDate).state.synced.count, 4)
        let exit = FakeSyncService(scenario: .scopeExit)
        XCTAssertEqual(exit.state.detached.map(\.title), ["Álgebra"])
        await exit.perform(.dismissError(id: FakeSyncService.uuid(94)))
        XCTAssertTrue(exit.state.detached.isEmpty)
    }
}

final class DisplayNameTests: XCTestCase {
    /// Two devices called «iPad» stay distinguishable: the later pairing reads «iPad (2)».
    func testRepeatedNamesAreNumberedInPairingOrder() {
        let a = SHA256Hex.digest(of: Data("a".utf8)), b = SHA256Hex.digest(of: Data("b".utf8)),
            c = SHA256Hex.digest(of: Data("c".utf8))
        let t = Date(timeIntervalSince1970: 1_000)
        let names = SyncDisplayNames.names([
            SyncPeer(pin: b, installation: .random(), name: "iPad", platform: .ipad, pairedAt: t.addingTimeInterval(5)),
            SyncPeer(pin: a, installation: .random(), name: "iPad", platform: .ipad, pairedAt: t),
            SyncPeer(pin: c, installation: .random(), name: "Mac", platform: .mac, pairedAt: t),
        ])
        XCTAssertEqual(names, [a: "iPad", b: "iPad (2)", c: "Mac"])
    }
}
