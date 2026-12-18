package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/** conformance/capacity/vectors.json (also run by the Swift CapacityTests) plus the reservation lifecycle. */
class CapacityTest {
    data class Scenario(
        val name: String,
        val free: Long,
        val held: Map<Sha256Hex, Long>,
        val plans: List<SyncPlanCost>,
        val expect: SyncJson,
        val fit: SyncJson,
    )

    private fun scenarios(): List<Scenario> = Corpus.json("capacity/vectors.json")["scenarios"]!!.items!!.map { s ->
        val held = s["held"]!!.members!!.associate { object_(it.first) to it.second.long!! }
        val plans = s["plans"]!!.items!!.map { p ->
            val objects = p["objects"]!!.items!!.map { SyncMessage.ObjectEntry(object_(it.items!![0].str!!), it.items!![1].long!!) }
            val a = p["apply"]!!.items!!
            SyncPlanCost(plan(p["plan"]!!.str!!), objects, SyncApplyCost(a[0].long, a[1].long, a[2].long))
        }
        Scenario(s["name"]!!.str!!, s["freeBytes"]!!.long!!, held, plans, s["expect"]!!, s["fit"]!!)
    }

    @Test
    fun selectionPeakVectors() {
        val rows = Corpus.json("capacity/vectors.json")["selectionPeak"]!!.items!!
        assertTrue(rows.size >= 4)
        for (row in rows) {
            val v = row.items!!.map { it.long!! }
            assertEquals("${v[0]}", v[1], SyncCapacityEstimate.selectionPeak(v[0]))
        }
    }

    @Test
    fun roundingVectors() {
        val rows = Corpus.json("capacity/vectors.json")["rounding"]!!.items!!
        assertTrue(rows.size > 4)
        for (row in rows) {
            val v = row.items!!.map { it.long!! }
            assertEquals("up ${v[0]}", v[1], SyncCapacityEstimate.megabytesUp(v[0]))
            assertEquals("down ${v[0]}", v[2], SyncCapacityEstimate.megabytesDown(v[0]))
        }
    }

    @Test
    fun estimatorScenarios() {
        val root = Corpus.json("capacity/vectors.json")
        val estimator = SyncDefaultCapacityEstimator(root["safetyReserveBytes"]!!.long!!)
        assertEquals(SyncDefaultCapacityEstimator.DEFAULT_SAFETY_RESERVE_BYTES, estimator.safetyReserveBytes)
        val all = scenarios()
        assertTrue(all.size >= 8)
        val epoch = WireUuid.random()
        for (s in all) {
            val held = { h: Sha256Hex -> s.held[h] ?: 0L }
            val e = estimator.estimate(s.plans, held, s.free)
            assertEquals(s.name, s.expect["downloadBytes"]!!.long, e.downloadBytes)
            assertEquals(s.name, s.expect["peakBytes"]!!.long, e.peakBytes)
            assertEquals(s.name, s.expect["measured"]!!.bool, e.measured)
            assertEquals(s.name, s.expect["ready"]!!.bool, e.ready)
            assertEquals(s.name, s.expect["deficitBytes"]!!.long, e.deficitBytes)
            val c = s.expect["capacity"]!!.items!!
            assertEquals(s.name, SyncMessage.Capacity(epoch, c[0].long!!, c[1].long!!, c[2].long!!, c[3].bool!!), e.capacity(epoch))
            val fit = SyncCapacityFit.fit(s.plans, estimator, held, s.free)
            assertEquals(s.name, s.fit["admitted"]!!.items!!.map { plan(it.str!!) }, fit.admitted)
            assertEquals(s.name, s.fit["deferred"]!!.items!!.map { plan(it.str!!) }, fit.deferred)
            assertTrue(s.name, fit.estimate.ready || fit.admitted.isEmpty())
        }
    }

    @Test
    fun prdScenarioBlocksThenRetrySucceedsAfterDroppingADocument() {
        val s = scenarios().first { it.name == "prd-60-free-50-download-70-peak" }
        val space = SyncFixedFreeSpace(s.free)
        val estimator = SyncDefaultCapacityEstimator()
        val reservations = SyncSpaceReservations(space)
        val first = estimator.estimate(s.plans, { 0 }, space.freeBytes())
        assertFalse(first.ready)
        assertEquals(10_000_000L, first.deficitBytes)
        try {
            reservations.reserveBatch(s.plans[0].plan, first)
            fail("reserved without space")
        } catch (e: SyncCapacityException.NoSpace) {
            assertEquals(10_000_000L, e.deficitBytes)
        }
        assertEquals(0L, reservations.outstandingBytes)
        val smaller = s.plans.take(1)
        val second = estimator.estimate(smaller, { 0 }, space.freeBytes())
        assertTrue(second.ready)
        reservations.reserveBatch(smaller[0].plan, second)
        assertEquals(48_000_000L, reservations.outstandingBytes)
        reservations.recheck(smaller[0].plan, 30_000_000)
        reservations.consume(smaller[0].plan, 30_000_000)
        space.value -= 30_000_000
        reservations.recheck(smaller[0].plan)
        reservations.release(smaller[0].plan)
        assertEquals(0L, reservations.outstandingBytes)
    }

    @Test(expected = SyncCapacityException.Unmeasured::class)
    fun unmeasuredBatchCannotReserve() {
        SyncSpaceReservations(SyncFixedFreeSpace(1_000_000_000))
            .reserveBatch(plan("a"), SyncCapacityEstimate(1, 1, 1_000_000_000, false))
    }

    @Test
    fun noSpaceDuringStagingAndAtCommitKeepsPriorContentAndReleasesOnlyTheFailedPlan() {
        val space = SyncFixedFreeSpace(100_000_000)
        val reservations = SyncSpaceReservations(space)
        val library = FakeReceiver(reservations, space)
        val a = plan("a")
        val b = plan("b")
        val c = plan("c")
        reservations.reserve(a, 20_000_000)
        reservations.reserve(b, 30_000_000)
        reservations.reserve(c, 30_000_000)
        library.stage(a, listOf(10_000_000, 10_000_000))
        library.commit(a)
        assertEquals(listOf(a), library.committed)

        library.stage(b, listOf(10_000_000))
        space.value -= 45_000_000
        try {
            library.stage(b, listOf(10_000_000))
            fail("staging past the disk")
        } catch (_: SyncCapacityException.NoSpace) {
        }
        library.discard(b)
        assertEquals(listOf(a), library.committed)
        assertNull(library.staged[b])
        assertEquals(listOf(c), reservations.reservedPlans())

        library.stage(c, listOf(15_000_000))
        space.value -= 15_000_000
        try {
            library.commit(c)
            fail("commit past the disk")
        } catch (_: SyncCapacityException.NoSpace) {
        }
        library.discard(c)
        assertEquals(listOf(a), library.committed)
        assertNull(library.staged[c])
        assertEquals(emptyList<WireUuid>(), reservations.reservedPlans())

        val retry = SyncDefaultCapacityEstimator().estimate(
            listOf(SyncPlanCost(c, listOf(SyncMessage.ObjectEntry(object_("small"), 1_000_000)), SyncApplyCost.ZERO)),
            { 0 }, space.freeBytes(),
        )
        assertTrue(retry.ready)
        reservations.reserveBatch(c, retry)
    }

    @Test
    fun freeSpaceProviders() {
        val file = SyncFileFreeSpace(File(System.getProperty("java.io.tmpdir"), "missing/library.db"))
        assertTrue(file.freeBytes() > 0)
        val override = SyncFreeSpaceOverride(file)
        override.override = 60_000_000
        assertEquals(60_000_000L, override.freeBytes())
        override.override = null
        assertNotEquals(60_000_000L, override.freeBytes())
    }

    private class FakeReceiver(val reservations: SyncSpaceReservations, val space: SyncFixedFreeSpace) {
        val staged = HashMap<WireUuid, Long>()
        val committed = mutableListOf<WireUuid>()

        fun stage(plan: WireUuid, chunks: List<Long>) {
            for (chunk in chunks) {
                reservations.recheck(plan, chunk)
                staged[plan] = (staged[plan] ?: 0) + chunk
                space.value -= chunk
                reservations.consume(plan, chunk)
            }
        }

        fun commit(plan: WireUuid) {
            reservations.recheck(plan)
            committed += plan
            staged.remove(plan)
            reservations.release(plan)
        }

        fun discard(plan: WireUuid) {
            staged.remove(plan)?.let { space.value += it }
            reservations.release(plan)
        }
    }

    companion object {
        fun object_(label: String) = Sha256Hex.digest("object:$label".toByteArray(Charsets.UTF_8))

        fun plan(label: String): WireUuid {
            val h = Sha256Hex.digest("plan:$label".toByteArray(Charsets.UTF_8)).value
            return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
        }
    }
}

/** ROOTS `bytes`: containers count everything under them once, whatever the adapter reports for the row itself. */
class RootBytesTest {
    @org.junit.Test
    fun containersSumTheirContentsOnce() {
        val lib = WireUuid.random(); val folder = WireUuid.random(); val sub = WireUuid.random()
        val a = WireUuid.random(); val b = WireUuid.random(); val c = WireUuid.random()
        val libreta = listOf(
            SyncRoot(lib, SyncRootKind.LIBRARY, "", null, 60), SyncRoot(folder, SyncRootKind.FOLDER, "", lib, 0),
            SyncRoot(sub, SyncRootKind.FOLDER, "", folder, 0), SyncRoot(a, SyncRootKind.DOCUMENT, "", folder, 10),
            SyncRoot(b, SyncRootKind.DOCUMENT, "", sub, 20), SyncRoot(c, SyncRootKind.DOCUMENT, "", lib, 30),
        )
        val s = SyncRoot.subtreeBytes(libreta)
        org.junit.Assert.assertEquals(listOf(60L, 30L, 20L, 30L), listOf(s[lib], s[folder], s[sub], s[c]))
        val lienzo = listOf(
            SyncRoot(lib, SyncRootKind.LIBRARY, "", null, 0), SyncRoot(folder, SyncRootKind.FOLDER, "", null, 5),
            SyncRoot(a, SyncRootKind.DOCUMENT, "", folder, 10),
        )
        val t = SyncRoot.subtreeBytes(lienzo)
        org.junit.Assert.assertEquals(listOf(15L, 15L, 10L), listOf(t[lib], t[folder], t[a]))
    }
}

/** Review round 3 (twin of CapacityTests.testFitAsksHeldOncePerHashAndMatchesTheNaiveFit). */
class CapacityFitCostTest {
    @org.junit.Test
    fun fitAsksHeldOncePerHashAndMatchesTheNaiveFit() {
        val estimator = SyncDefaultCapacityEstimator(1_000)
        fun hash(i: Int) = Sha256Hex.digest("o$i".toByteArray())
        val rng = java.util.Random(7)
        val plans = (0 until 200).map { p ->
            val objects = (0 until 1000).map { k ->
                if (k < 50) SyncMessage.ObjectEntry(hash(k), 100L + rng.nextInt(21))
                else SyncMessage.ObjectEntry(hash(p * 1000 + k), 1L + rng.nextInt(400))
            }
            SyncPlanCost(CapacityTest.plan("p$p"), objects, SyncApplyCost(rng.nextInt(5_001).toLong(), 0, 200_000))
        }
        val heldMap = (0 until 40).associate { hash(it * 7) to 60L }
        var calls = 0
        val fit = SyncCapacityFit.fit(plans, estimator, { calls++; heldMap[it] ?: 0 }, 10_000_000)
        val unique = plans.flatMap { p -> p.objects.map { it.hash } }.toSet().size
        org.junit.Assert.assertTrue("one held() per unique hash", calls <= unique)
        org.junit.Assert.assertTrue(fit.admitted.isNotEmpty() && fit.deferred.isNotEmpty())
        val few = plans.take(30)
        val h = { x: Sha256Hex -> heldMap[x] ?: 0 }
        val tight = estimator.estimate(few.take(12), h, 0).peakBytes
        val chosen = mutableListOf<SyncPlanCost>()
        val deferred = mutableListOf<WireUuid>()
        for (p in few) if (estimator.estimate(chosen + p, h, tight).ready) chosen += p else deferred += p.plan
        val quick = SyncCapacityFit.fit(few, estimator, h, tight)
        org.junit.Assert.assertEquals(chosen.map { it.plan }, quick.admitted)
        org.junit.Assert.assertEquals(deferred, quick.deferred)
        org.junit.Assert.assertEquals(estimator.estimate(chosen, h, tight), quick.estimate)
    }
}
