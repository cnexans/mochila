package dev.mochila.sync.android

import dev.mochila.sync.SyncEndpoint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NsdDiscoveryTest {
    private fun attrs(vararg pairs: Pair<String, String>) = pairs.associate { it.first to it.second.toByteArray() }

    @Test
    fun txtHoldsOnlyVersionAndApp() {
        assertEquals(mapOf("v" to "1", "app" to "lienzo"), NsdDiscovery.txtRecord("lienzo"))
    }

    @Test
    fun keepsOnlyThisAppAtProtocolOne() {
        val s = NsdDiscovery.serviceFrom("mochila-0a1b", attrs("v" to "1", "app" to "libreta"), "10.0.2.2", 5584, "libreta")
        assertEquals(SyncEndpoint("10.0.2.2", 5584), s?.endpoint)
        assertEquals("mochila-0a1b", s?.alias)
        assertNull(NsdDiscovery.serviceFrom("x", attrs("v" to "1", "app" to "lienzo"), "h", 1, "libreta"))
        assertNull(NsdDiscovery.serviceFrom("x", attrs("v" to "2", "app" to "libreta"), "h", 1, "libreta"))
        assertNull(NsdDiscovery.serviceFrom("x", attrs("app" to "libreta"), "h", 1, "libreta"))
        assertNull(NsdDiscovery.serviceFrom("x", attrs("v" to "1", "app" to "libreta"), "h", 0, "libreta"))
    }
}

/** Review round 3: bounded, one-shot resolution that never starves a new device behind other services. */
class NsdResolveQueueTest {
    @Test
    fun resolvesAtMostThreeAtATimeAndStartsTheNextWhenOneAnswers() {
        val q = NsdResolveQueue<Int>()
        val started = (1..12).flatMap { q.found("s$it", it) }.map { it.first }
        assertEquals(listOf("s1", "s2", "s3"), started)
        assertEquals(listOf("s4"), q.resolved("s1", otherApp = true).map { it.first })
        assertEquals(3, q.activeCount)
    }

    @Test
    fun anotherAppIsIgnoredUntilLostAndAFailedRegistrationIsRetried() {
        val q = NsdResolveQueue<Int>(maxActive = 1, maxAttempts = 2)
        assertEquals(listOf("lienzo"), q.found("lienzo", 1).map { it.first })
        q.resolved("lienzo", otherApp = true)
        assertEquals("ignored while it stays on the network", emptyList<Any>(), q.found("lienzo", 1))
        assertEquals(listOf("ipad"), q.found("ipad", 2).map { it.first })
        assertEquals("retried once", listOf("ipad"), q.failed("ipad", 2).map { it.first })
        assertEquals("then dropped until found again", emptyList<Any>(), q.failed("ipad", 2))
        assertEquals(listOf("ipad"), q.found("ipad", 2).map { it.first })
        val (wasActive, _) = q.lost("ipad")
        assertEquals(true, wasActive)
        q.lost("lienzo")
        assertEquals("a lost service resolves again when found", listOf("lienzo"), q.found("lienzo", 1).map { it.first })
    }
}
