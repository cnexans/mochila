package dev.mochila.sync.net

import dev.mochila.sync.SyncDiscovery
import org.junit.Assert.assertEquals
import org.junit.Test

class SyncNetTest {
    @Test
    fun serviceTypeIsTheProvisionalMochilaService() {
        assertEquals("_mochila._tcp", SyncDiscovery.SERVICE_TYPE)
    }
}
