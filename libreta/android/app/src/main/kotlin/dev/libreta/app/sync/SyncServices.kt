package dev.libreta.app.sync

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncService
import dev.mochila.sync.WireUuid

/**
 * The app's one [SyncService]. Wave 1 (sync/CONTRACTS.md, track T7) builds the screens against [FakeSyncService];
 * wave 2 installs the real SyncController here (AndroidKeyStore identity, NSD, lifecycle). The fake starts with sync
 * off, so nothing changes for the user until they turn it on.
 */
object SyncServices {
    const val APP = "libreta"

    /** Debug builds only: `--es mochila.sync.fake <SCENARIO>` starts the screens on a FakeSyncService scenario. */
    const val EXTRA_FAKE_SCENARIO = "mochila.sync.fake"

    /** Debug builds only, with the fake: `--es mochila.sync.fakeFolder <folder id>` maps that folder to the fake's item 10. */
    const val EXTRA_FAKE_FOLDER = "mochila.sync.fakeFolder"

    /** Local folder or notebook id → wire document ID (the adapter's mapping once the SyncController lands). */
    @Volatile
    var wireId: (String) -> WireUuid? = { WireUuid.parse(it) }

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
        intent.getStringExtra(EXTRA_FAKE_FOLDER)?.let { folder ->
            wireId = { if (it == folder) FakeSyncService.uuid(10) else WireUuid.parse(it) }
        }
    }

    /**
     * Whether the folder is inside some pair's approved selection: moving it to the Papelera first explains that the
     * deletion reaches its subtree on every device that syncs it (PRD «Deletion and recovery»).
     */
    fun isSynced(localId: String, service: SyncService = service()): Boolean {
        val s = service.state.value
        if (s.consent != SyncConsentState.ON) return false
        return wireId(localId)?.let { it in s.synced } ?: false
    }

    /** A scanned QR as a pairing method, or null when it is not a pairing code for this app. */
    fun decodeQr(text: String): SyncPairingMethod? =
        runCatching { SyncPairingMethod.ScannedQr(SyncPairingUri.decode(text, APP)) }.getOrNull()
}
