package dev.libreta.app.sync

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * MainActivity is exported: another app's intent can carry `MOCHILA_SYNC_E2E=1` and the e2e extras. They count only in
 * a process where the sync/e2e instrumentation set the `mochila.sync.e2e=1` system property (findings round 2).
 */
class SyncE2eGateTest {
    @Test
    fun intentExtrasAloneDoNotEnableTheE2eHooks() {
        assertFalse(SyncServices.e2eExtrasAllowed("1", null))
        assertFalse(SyncServices.e2eExtrasAllowed("1", "0"))
        assertFalse(SyncServices.e2eExtrasAllowed(null, "1"))
        assertFalse(SyncServices.e2eExtrasAllowed("true", "1"))
        assertTrue(SyncServices.e2eExtrasAllowed("1", "1"))
    }
}
