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
