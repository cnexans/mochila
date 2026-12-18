import Foundation
import XCTest
@testable import MochilaSyncCore

/// conformance/capacity/vectors.json (also run by the Kotlin CapacityTest) plus the reservation lifecycle.
final class CapacityTests: XCTestCase {
    static func object(_ label: String) -> SHA256Hex { SHA256Hex.digest(of: Array("object:\(label)".utf8)) }

    static func plan(_ label: String) -> WireUUID {
        let h = Array(SHA256Hex.digest(of: Array("plan:\(label)".utf8)).string.utf8.prefix(32))
        func part(_ range: Range<Int>) -> String { String(decoding: h[range], as: UTF8.self) }
        return WireUUID("\(part(0..<8))-\(part(8..<12))-\(part(12..<16))-\(part(16..<20))-\(part(20..<32))")!
    }

    struct Scenario {
        var name: String
        var free: Int
        var held: [SHA256Hex: Int]
        var plans: [SyncPlanCost]
        var expect: SyncJSON
        var fit: SyncJSON
    }

    func scenarios() throws -> [Scenario] {
        let root = try Corpus.json("capacity/vectors.json")
        return try XCTUnwrap(root["scenarios"]?.arrayValue).map { s in
            var held: [SHA256Hex: Int] = [:]
            for m in s["held"]?.membersValue ?? [] { held[Self.object(m.key)] = m.value.intValue! }
            let plans: [SyncPlanCost] = (s["plans"]?.arrayValue ?? []).map { p in
                let objects = p["objects"]!.arrayValue!.map { o in
                    SyncMessage.ObjectEntry(hash: Self.object(o.arrayValue![0].stringValue!), bytes: o.arrayValue![1].intValue!)
                }
                let a = p["apply"]!.arrayValue!
                return SyncPlanCost(plan: Self.plan(p["plan"]!.stringValue!), objects: objects,
                                    apply: SyncApplyCost(scratchBytes: a[0].intValue, finalCopyBytes: a[1].intValue,
                                                         journalBytes: a[2].intValue))
            }
            return Scenario(name: s["name"]!.stringValue!, free: s["freeBytes"]!.intValue!, held: held, plans: plans,
                            expect: s["expect"]!, fit: s["fit"]!)
        }
    }

    func testRoundingVectors() throws {
        let root = try Corpus.json("capacity/vectors.json")
        let rows = try XCTUnwrap(root["rounding"]?.arrayValue)
        XCTAssertGreaterThan(rows.count, 4)
        for row in rows {
            let v = row.arrayValue!.map { $0.intValue! }
            XCTAssertEqual(SyncCapacityEstimate.megabytesUp(v[0]), v[1], "up \(v[0])")
            XCTAssertEqual(SyncCapacityEstimate.megabytesDown(v[0]), v[2], "down \(v[0])")
        }
    }

    func testSelectionPeakVectors() throws {
        let rows = try XCTUnwrap(try Corpus.json("capacity/vectors.json")["selectionPeak"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(rows.count, 4)
        for row in rows {
            let v = row.arrayValue!.map { $0.intValue! }
            XCTAssertEqual(SyncCapacityEstimate.selectionPeak(downloadBytes: v[0]), v[1], "\(v[0])")
        }
    }

    func testEstimatorScenarios() throws {
        let root = try Corpus.json("capacity/vectors.json")
        let estimator = SyncDefaultCapacityEstimator(safetyReserveBytes: root["safetyReserveBytes"]!.intValue!)
        XCTAssertEqual(estimator.safetyReserveBytes, SyncDefaultCapacityEstimator.defaultSafetyReserveBytes)
        let all = try scenarios()
        XCTAssertGreaterThanOrEqual(all.count, 8)
        let epoch = WireUUID.random()
        for s in all {
            let e = estimator.estimate(plans: s.plans, held: { s.held[$0] ?? 0 }, freeBytes: s.free)
            XCTAssertEqual(e.downloadBytes, s.expect["downloadBytes"]?.intValue, s.name)
            XCTAssertEqual(e.peakBytes, s.expect["peakBytes"]?.intValue, s.name)
            XCTAssertEqual(e.measured, s.expect["measured"]?.boolValue, s.name)
            XCTAssertEqual(e.ready, s.expect["ready"]?.boolValue, s.name)
            XCTAssertEqual(e.deficitBytes, s.expect["deficitBytes"]?.intValue, s.name)
            let c = s.expect["capacity"]!.arrayValue!
            XCTAssertEqual(e.capacity(epoch: epoch),
                           SyncMessage.Capacity(epoch: epoch, downloadMB: c[0].intValue!, peakMB: c[1].intValue!,
                                                freeMB: c[2].intValue!, ready: c[3].boolValue!), s.name)
            let fit = SyncCapacityFit.fit(plans: s.plans, estimator: estimator, held: { s.held[$0] ?? 0 },
                                          freeBytes: s.free)
            XCTAssertEqual(fit.admitted, s.fit["admitted"]!.arrayValue!.map { Self.plan($0.stringValue!) }, s.name)
            XCTAssertEqual(fit.deferred, s.fit["deferred"]!.arrayValue!.map { Self.plan($0.stringValue!) }, s.name)
            XCTAssertTrue(fit.estimate.ready || fit.admitted.isEmpty, s.name)
        }
    }

    /// PRD «Temporary storage»: 60 MB free blocks a 50 MB download needing 70 MB peak and names a 10 MB deficit; after
    /// dropping one document the batch is ready, it reserves and the retry commits.
    func testPRDScenarioBlocksThenRetrySucceedsAfterDroppingADocument() throws {
        let s = try XCTUnwrap(scenarios().first { $0.name == "prd-60-free-50-download-70-peak" })
        let space = SyncFixedFreeSpace(bytes: s.free)
        let estimator = SyncDefaultCapacityEstimator()
        let reservations = SyncSpaceReservations(provider: space)
        let first = estimator.estimate(plans: s.plans, held: { _ in 0 }, freeBytes: try space.freeBytes())
        XCTAssertFalse(first.ready)
        XCTAssertEqual(first.deficitBytes, 10_000_000)
        XCTAssertThrowsError(try reservations.reserve(batch: s.plans[0].plan, estimate: first)) {
            XCTAssertEqual($0 as? SyncCapacityError, .noSpace(deficitBytes: 10_000_000))
        }
        XCTAssertEqual(reservations.outstandingBytes, 0)

        let smaller = Array(s.plans.prefix(1))
        let second = estimator.estimate(plans: smaller, held: { _ in 0 }, freeBytes: try space.freeBytes())
        XCTAssertTrue(second.ready)
        try reservations.reserve(batch: smaller[0].plan, estimate: second)
        XCTAssertEqual(reservations.outstandingBytes, 48_000_000)
        // Staging writes the download, then the commit runs after a final recheck.
        try reservations.recheck(plan: smaller[0].plan, upcoming: 30_000_000)
        reservations.consume(plan: smaller[0].plan, bytes: 30_000_000)
        space.value -= 30_000_000
        try reservations.recheck(plan: smaller[0].plan)
        reservations.release(plan: smaller[0].plan)
        XCTAssertEqual(reservations.outstandingBytes, 0)
    }

    func testUnmeasuredBatchCannotReserve() throws {
        let reservations = SyncSpaceReservations(provider: SyncFixedFreeSpace(bytes: 1_000_000_000))
        let e = SyncCapacityEstimate(downloadBytes: 1, peakBytes: 1, freeBytes: 1_000_000_000, measured: false)
        XCTAssertThrowsError(try reservations.reserve(batch: Self.plan("a"), estimate: e)) {
            XCTAssertEqual($0 as? SyncCapacityError, .unmeasured)
        }
    }

    /// NO_SPACE during staging and at commit: the failing plan's reservation is released, the other plan's reservation
    /// and the already committed content stay, nothing of the failed plan stays pinned, and a replan fits.
    func testNoSpaceDuringStagingAndAtCommitKeepsPriorContentAndReleasesOnlyTheFailedPlan() throws {
        let space = SyncFixedFreeSpace(bytes: 100_000_000)
        let reservations = SyncSpaceReservations(provider: space)
        let library = FakeReceiver(reservations: reservations, space: space)
        let a = Self.plan("a"), b = Self.plan("b"), c = Self.plan("c")
        try reservations.reserve(plan: a, bytes: 20_000_000)
        try reservations.reserve(plan: b, bytes: 30_000_000)
        try reservations.reserve(plan: c, bytes: 30_000_000)

        try library.stage(plan: a, chunks: [10_000_000, 10_000_000])
        try library.commit(plan: a)
        XCTAssertEqual(library.committed, [a])

        // Another app fills the disk while b stages its second chunk.
        try library.stage(plan: b, chunks: [10_000_000])
        space.value -= 45_000_000
        XCTAssertThrowsError(try library.stage(plan: b, chunks: [10_000_000])) {
            guard case .noSpace = $0 as? SyncCapacityError else { return XCTFail("\($0)") }
        }
        library.discard(plan: b)
        XCTAssertEqual(library.committed, [a], "prior commits stay")
        XCTAssertNil(library.staged[b], "no partial object of the failed plan stays pinned")
        XCTAssertEqual(reservations.reservedPlans(), [c], "a released at its commit, b at its failure")

        // c staged fully, then space vanishes before its commit.
        try library.stage(plan: c, chunks: [15_000_000])
        space.value -= 15_000_000
        XCTAssertThrowsError(try library.commit(plan: c))
        library.discard(plan: c)
        XCTAssertEqual(library.committed, [a])
        XCTAssertNil(library.staged[c])
        XCTAssertEqual(reservations.reservedPlans(), [])

        // Replan: a smaller plan fits in what is left.
        let free = try space.freeBytes()
        let retry = SyncDefaultCapacityEstimator().estimate(
            plans: [SyncPlanCost(plan: c, objects: [.init(hash: Self.object("small"), bytes: 1_000_000)], apply: .zero)],
            held: { _ in 0 }, freeBytes: free)
        XCTAssertTrue(retry.ready)
        try reservations.reserve(batch: c, estimate: retry)
    }

    func testFreeSpaceProviders() throws {
        let volume = SyncVolumeFreeSpace(url: FileManager.default.temporaryDirectory.appendingPathComponent("missing.db"))
        XCTAssertGreaterThan(try volume.freeBytes(), 0)
        let override = SyncFreeSpaceOverride(base: volume)
        XCTAssertGreaterThan(try override.freeBytes(), 0)
        override.override = 60_000_000
        XCTAssertEqual(try override.freeBytes(), 60_000_000)
        override.override = nil
        XCTAssertNotEqual(try override.freeBytes(), 60_000_000)
    }
}

/// A receiver that stages chunks and commits plans the way the session does: recheck before each write and before
/// the commit, consume after each write, and drop staging on failure.
private final class FakeReceiver {
    let reservations: SyncSpaceReservations
    let space: SyncFixedFreeSpace
    var staged: [WireUUID: Int] = [:]
    var committed: [WireUUID] = []

    init(reservations: SyncSpaceReservations, space: SyncFixedFreeSpace) {
        self.reservations = reservations
        self.space = space
    }

    func stage(plan: WireUUID, chunks: [Int]) throws {
        for chunk in chunks {
            try reservations.recheck(plan: plan, upcoming: chunk)
            staged[plan, default: 0] += chunk
            space.value -= chunk
            reservations.consume(plan: plan, bytes: chunk)
        }
    }

    func commit(plan: WireUUID) throws {
        try reservations.recheck(plan: plan)
        committed.append(plan)
        staged[plan] = nil
        reservations.release(plan: plan)
    }

    func discard(plan: WireUUID) {
        if let bytes = staged.removeValue(forKey: plan) { space.value += bytes }
        reservations.release(plan: plan)
    }
}

/// ROOTS `bytes`: containers count everything under them once, whatever the adapter reports for the row itself.
final class RootBytesTests: XCTestCase {
    func testContainersSumTheirContentsOnce() {
        let lib = WireUUID.random(), folder = WireUUID.random(), sub = WireUUID.random()
        let a = WireUUID.random(), b = WireUUID.random(), c = WireUUID.random()
        // Libreta-like: the library row already totals, folders report 0.
        let libreta = [SyncRoot(id: lib, kind: .library, title: "", parent: nil, bytes: 60),
                       SyncRoot(id: folder, kind: .folder, title: "", parent: lib, bytes: 0),
                       SyncRoot(id: sub, kind: .folder, title: "", parent: folder, bytes: 0),
                       SyncRoot(id: a, kind: .document, title: "", parent: folder, bytes: 10),
                       SyncRoot(id: b, kind: .document, title: "", parent: sub, bytes: 20),
                       SyncRoot(id: c, kind: .document, title: "", parent: lib, bytes: 30)]
        let s = SyncRoot.subtreeBytes(libreta)
        XCTAssertEqual(s[lib], 60)
        XCTAssertEqual(s[folder], 30)
        XCTAssertEqual(s[sub], 20)
        XCTAssertEqual(s[c], 30)
        // Lienzo-like: the library row reports 0, top-level boards have no parent, folders have their own bytes.
        let lienzo = [SyncRoot(id: lib, kind: .library, title: "", parent: nil, bytes: 0),
                      SyncRoot(id: folder, kind: .folder, title: "", parent: nil, bytes: 5),
                      SyncRoot(id: a, kind: .document, title: "", parent: folder, bytes: 10)]
        let t = SyncRoot.subtreeBytes(lienzo)
        XCTAssertEqual(t[lib], 15)
        XCTAssertEqual(t[folder], 15)
        XCTAssertEqual(t[a], 10)
    }

    /// Review round 3: a low-space receiver with many plans of many objects must answer CAPACITY quickly. `held` (a
    /// database lookup per call in the apps) runs once per unique hash, and the result equals the plan-by-plan re-estimate.
    func testFitAsksHeldOncePerHashAndMatchesTheNaiveFit() {
        let estimator = SyncDefaultCapacityEstimator(safetyReserveBytes: 1_000)
        func hash(_ i: Int) -> SHA256Hex { SHA256Hex.digest(of: Data("o\(i)".utf8)) }
        var rng = SystemRandomNumberGenerator()
        var plans: [SyncPlanCost] = []
        for p in 0..<200 {
            // Shared objects (repeated across plans, sometimes with a larger announced size) and plan-own objects.
            let objects = (0..<1000).map { k -> SyncMessage.ObjectEntry in
                k < 50 ? .init(hash: hash(k), bytes: 100 + Int.random(in: 0...20, using: &rng))
                       : .init(hash: hash(p * 1000 + k), bytes: Int.random(in: 1...400, using: &rng))
            }
            plans.append(SyncPlanCost(plan: SyncIDs.label("plan:\(p)"), objects: objects,
                                      apply: SyncApplyCost(scratchBytes: Int.random(in: 0...5_000, using: &rng), finalCopyBytes: 0,
                                                           journalBytes: 200_000)))
        }
        let heldMap = Dictionary(uniqueKeysWithValues: (0..<40).map { (hash($0 * 7), 60) })
        var calls = 0
        let free = 10_000_000
        let fit = SyncCapacityFit.fit(plans: plans, estimator: estimator, held: { calls += 1; return heldMap[$0] ?? 0 },
                                      freeBytes: free)
        let unique = Set(plans.flatMap { $0.objects.map(\.hash) }).count
        XCTAssertLessThanOrEqual(calls, unique, "one held() per unique hash")
        XCTAssertFalse(fit.admitted.isEmpty)
        XCTAssertFalse(fit.deferred.isEmpty)
        // The naive fit over the first 30 plans (it is quadratic) gives the same split and estimate.
        let few = Array(plans.prefix(30))
        let tight = estimator.estimate(plans: Array(few.prefix(12)), held: { heldMap[$0] ?? 0 }, freeBytes: 0).peakBytes
        var chosen: [SyncPlanCost] = [], deferred: [WireUUID] = []
        for p in few {
            if estimator.estimate(plans: chosen + [p], held: { heldMap[$0] ?? 0 }, freeBytes: tight).ready { chosen.append(p) }
            else { deferred.append(p.plan) }
        }
        let quick = SyncCapacityFit.fit(plans: few, estimator: estimator, held: { heldMap[$0] ?? 0 }, freeBytes: tight)
        XCTAssertEqual(quick.admitted, chosen.map(\.plan))
        XCTAssertEqual(quick.deferred, deferred)
        XCTAssertEqual(quick.estimate, estimator.estimate(plans: chosen, held: { heldMap[$0] ?? 0 }, freeBytes: tight))
    }
}
