package dev.libreta.app.sync

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncService

/**
 * The app's one [SyncService]. Wave 1 (sync/CONTRACTS.md, track T7) builds the screens against [FakeSyncService];
 * wave 2 installs the real SyncController here (AndroidKeyStore identity, NSD, lifecycle). The fake starts with sync
 * off, so nothing changes for the user until they turn it on.
 */
object SyncServices {
    const val APP = "libreta"

    /** Debug builds only: `--es mochila.sync.fake <SCENARIO>` starts the screens on a FakeSyncService scenario. */
    const val EXTRA_FAKE_SCENARIO = "mochila.sync.fake"

    @Volatile
    private var installed: SyncService? = null

    fun service(): SyncService = installed ?: synchronized(this) {
        installed ?: FakeSyncService(FakeSyncService.Scenario.OFF, APP).also { installed = it }
    }

    /** Replaces the service (tests, debug scenarios, and wave 2's controller). */
    fun install(service: SyncService) {
        installed = service
    }

    /** Applies the debug scenario extra, if any. Ignored in release builds. */
    fun applyDebugExtras(context: Context, intent: Intent?) {
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        val name = intent?.getStringExtra(EXTRA_FAKE_SCENARIO) ?: return
        val scenario = FakeSyncService.Scenario.entries.firstOrNull { it.name == name } ?: return
        install(FakeSyncService(scenario, APP))
    }

    /** A scanned QR as a pairing method, or null when it is not a pairing code for this app. */
    fun decodeQr(text: String): SyncPairingMethod? =
        runCatching { SyncPairingMethod.ScannedQr(SyncPairingUri.decode(text, APP)) }.getOrNull()
}
