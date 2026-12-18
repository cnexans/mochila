package dev.libreta.app.sync

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Build
import android.provider.Settings
import android.util.Log
import dev.libreta.app.Libraries
import dev.libreta.app.LibraryConfig
import dev.libreta.sync.LibretaDirtyEditorProbe
import dev.libreta.sync.LibretaSyncAdapter
import dev.libreta.sync.LibretaSyncChange
import dev.libreta.sync.LibretaSyncSql
import dev.libreta.sync.SyncStoreIdMap
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDiagnostics
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncFreeSpaceOverride
import dev.mochila.sync.SyncLifecycleSettings
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncService
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.WireUuid
import dev.mochila.sync.android.AndroidKeyStoreIdentityProvider
import dev.mochila.sync.android.NsdDiscovery
import dev.mochila.sync.android.StatFsFreeSpaceProvider
import dev.mochila.sync.android.SyncAndroidLifecycle
import dev.mochila.sync.net.SyncController
import dev.mochila.sync.net.SyncTlsConnector
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/**
 * The app's one [SyncService]: the real [SyncController] once [start] ran (LibretaApplication), with AndroidKeyStore
 * identity, NSD, StatFs and ProcessLifecycleOwner. Sync stays off until the user turns it on: before that nothing is
 * created and nothing touches the network (NoNetworkTest, SyncControllerTest).
 */
object SyncServices {
    const val APP = "libreta"

    /** Debug builds only: `--es mochila.sync.fake <SCENARIO>` starts the screens on a FakeSyncService scenario. */
    const val EXTRA_FAKE_SCENARIO = "mochila.sync.fake"

    // Debug e2e hooks (sync/e2e): test-environment substitutes, never product behavior. Active only in debuggable
    // builds and only when the launch carries `--es MOCHILA_SYNC_E2E 1` inside a process where the e2e
    // instrumentation set the `mochila.sync.e2e=1` system property ([e2eExtrasAllowed]).
    const val EXTRA_E2E = "MOCHILA_SYNC_E2E"
    /** A scanned QR payload to inject (emulators have no usable camera). */
    const val EXTRA_INJECT_QR = "mochila.sync.injectQr"
    /** Fixed listener port, for `adb forward` to an emulator. */
    const val EXTRA_LISTEN_PORT = "mochila.sync.port"
    /** `host:port` the QR advertises instead of the device's addresses (10.0.2.2 and forwarded ports under NAT). */
    const val EXTRA_ENDPOINT = "mochila.sync.endpoint"
    /** Free bytes the capacity checks see instead of StatFs. */
    const val EXTRA_FREE_BYTES = "mochila.sync.freeBytes"
    /** Logcat tag where e2e runs read the displayed QR payload and SAS code. */
    const val LOG_TAG = "MochilaSyncE2E"

    /** Debug builds only, with the fake: `--es mochila.sync.fakeFolder <folder id>` maps that folder to the fake's item 10. */
    const val EXTRA_FAKE_FOLDER = "mochila.sync.fakeFolder"

    /**
     * Local folder or notebook id → wire document ID. [start] points it at the running adapter's mapping
     * ([LibretaSyncAdapter.wireId], like Apple's `SyncAppHost` over `SyncStoreIDMap` and Lienzo's `SyncServices.wireId`):
     * Libreta's logical IDs are random, never derived from local ids.
     */
    @Volatile
    var wireId: (String) -> WireUuid? = { WireUuid.parse(it) }

    @Volatile
    private var installed: SyncService? = null

    @Volatile
    var controller: SyncController? = null
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val _changes = MutableSharedFlow<LibretaSyncChange>(extraBufferCapacity = 64)

    /** Notebooks and folders a received revision changed (the library and an open editor reload). */
    val changes: SharedFlow<LibretaSyncChange> = _changes.asSharedFlow()

    /**
     * Writes to the app's store made outside the view model (the e2e harness' seed and edit ops, a test-environment
     * substitute for typing them in the UI): the library reloads as after a received revision.
     */
    fun notifyExternalWrite(notebooks: List<String> = emptyList()) {
        _changes.tryEmit(LibretaSyncChange(notebooks, emptyList()))
    }

    /** Unsaved editor state (a text session): apply defers that notebook. Set by AppViewModel. */
    @Volatile
    var editorProbe: LibretaDirtyEditorProbe? = null

    private object E2e {
        @Volatile var active = false
        @Volatile var listenPort = 0
        @Volatile var endpoint: SyncEndpoint? = null
        /** Where the paired device listens when discovery cannot see it (emulators behind NAT). */
        @Volatile var peerEndpoint: SyncEndpoint? = null
        /** File the redacted diagnostics lines are appended to (harness `mochila.sync.diagnostics`). */
        @Volatile var diagnostics: String? = null
    }

    private var freeSpace: SyncFreeSpaceOverride? = null

    /**
     * The installed service. Before [start] ran (an entry point that never reached the Application) sync is simply
     * off and inert: a FakeSyncService is only ever installed by debug scenarios, never as a fallback.
     */
    fun service(): SyncService = installed ?: Inert

    /** Sync off; every action is ignored. */
    internal object Inert : SyncService {
        override val state: kotlinx.coroutines.flow.StateFlow<dev.mochila.sync.SyncServiceState> =
            kotlinx.coroutines.flow.MutableStateFlow(dev.mochila.sync.SyncServiceState())
        override suspend fun perform(action: SyncServiceAction) = Unit
    }

    /** Replaces the service (tests and debug scenarios). */
    fun install(service: SyncService) {
        installed = service
    }

    /** Builds and installs the real controller and hooks it to the process lifecycle. Main thread, once. */
    @Synchronized
    fun start(context: Context) {
        if (controller != null) return
        val app = context.applicationContext
        val free = SyncFreeSpaceOverride(StatFsFreeSpaceProvider(LibraryConfig.root(app)))
        freeSpace = free
        val env = SyncController.Environment(
            settings = PreferenceSettings(app),
            openStore = { SqlSyncStore(LibretaSyncSql(Libraries.store(app))) },
            openAdapter = { store ->
                val library = ((store as SqlSyncStore).sql as LibretaSyncSql).store
                LibretaSyncAdapter(library, store.sql, SyncStoreIdMap(store)) { id -> editorProbe?.hasUnsavedEdits(id) == true }
                    .also { it.applier.addListener { change -> _changes.tryEmit(change) } }
            },
            enableAdapter = { (it as LibretaSyncAdapter).enable() },
            identity = { AndroidKeyStoreIdentityProvider().loadOrCreate(APP) },
            connector = { SyncTlsConnector(it) },
            discovery = { NsdDiscovery(app) },
            freeSpace = free,
            stagingDirectory = { File(LibraryConfig.root(app), "sync-staging") },
            deviceName = { deviceName(app) },
            localEndpoints = { port -> E2e.endpoint?.let { listOf(it) } ?: localEndpoints(port) },
            listenPort = { E2e.listenPort },
            peerEndpoint = { E2e.peerEndpoint },
            diagnostics = SyncDiagnostics(sink = { line ->
                E2e.diagnostics?.let { path -> runCatching { File(path).appendText(line + "\n") } }
            }),
        )
        val c = SyncController(APP, env)
        controller = c
        installed = c
        wireId = { (c.currentAdapter as? LibretaSyncAdapter)?.wireId(it) }
        SyncAndroidLifecycle(app, c.lifecycle).attach()
        c.start()
        scope.launch {
            c.state.map { it.pairing }.distinctUntilChanged().collect { p ->
                if (!E2e.active) return@collect
                when (p) {
                    is SyncPairingState.ShowingQr -> Log.i(LOG_TAG, "qr=${p.qrText}")
                    is SyncPairingState.ComparingCode -> Log.i(LOG_TAG, "sas=${p.code.digits}")
                    is SyncPairingState.Paired -> Log.i(LOG_TAG, "paired")
                    is SyncPairingState.Failed -> Log.i(LOG_TAG, "failed=${p.error.code}")
                    else -> {}
                }
            }
        }
    }

    /**
     * The library this process works on changed after [start] (LibraryConfig.overrideRoot, set by instrumentation
     * after Application.onCreate already built the controller): consent and pause are stored per library, so the
     * controller reads them again and starts the engine if that library has sync on. Without this an app restart under
     * the e2e harness came back with sync off (fix-3 «Android restart»). The engine is only ever started here, never
     * stopped: the default library is never synced by the harness.
     */
    fun libraryChanged() {
        val c = controller ?: return
        c.start()
        c.refresh()
    }

    /**
     * Whether a launch intent's e2e extras (injected QR, endpoint, port, free space) are honored. MainActivity is
     * exported, so the extra alone would let any app on a device with a debug build start a pairing to an endpoint and
     * key it chooses: the extras also need the `mochila.sync.e2e=1` system property, which only code in this process
     * (the sync/e2e instrumentation driver) can set.
     */
    internal fun e2eExtrasAllowed(extra: String?, property: String?): Boolean = extra == "1" && property == "1"

    /** Applies the debug extras, if any (fake scenario, e2e hooks). Ignored in release builds. */
    fun applyDebugExtras(context: Context, intent: Intent?) {
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        applyE2eProperties()
        if (intent == null) return
        intent.getStringExtra(EXTRA_FAKE_SCENARIO)?.let { name ->
            FakeSyncService.Scenario.entries.firstOrNull { it.name == name }?.let { install(FakeSyncService(it, APP)) }
            intent.getStringExtra(EXTRA_FAKE_FOLDER)?.let { folder ->
                wireId = { if (it == folder) FakeSyncService.uuid(10) else WireUuid.parse(it) }
            }
        }
        if (!e2eExtrasAllowed(intent.getStringExtra(EXTRA_E2E), System.getProperty("mochila.sync.e2e"))) return
        E2e.active = true
        intent.getStringExtra(EXTRA_LISTEN_PORT)?.toIntOrNull()?.takeIf { it in 1..65535 }?.let { E2e.listenPort = it }
        intent.getStringExtra(EXTRA_ENDPOINT)?.let { parseEndpoint(it) }?.let { E2e.endpoint = it }
        intent.getStringExtra(EXTRA_FREE_BYTES)?.toLongOrNull()?.let { freeSpace?.override = it }
        intent.getStringExtra(EXTRA_INJECT_QR)?.let { decodeQr(it) }?.let { method ->
            scope.launch { service().perform(SyncServiceAction.StartPairing(method)) }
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

    /**
     * The trashed notebooks and folders of `trash` whose deletion the sync section of the Papelera lists (a restorable
     * marker): the Papelera shows each once, there, and «Vaciar Papelera» keeps them until the sync retention ends
     * (review fix 3; Apple `SyncAppHost.syncTrashed(in:)`).
     */
    fun syncTrashed(trash: dev.libreta.core.TrashContents, state: dev.mochila.sync.SyncServiceState): Set<String> {
        if (state.consent != SyncConsentState.ON || state.trash.isEmpty()) return emptySet()
        val docs = state.trash.map { it.doc }.toSet()
        return (trash.notebooks.map { it.id } + trash.folders.map { it.id }).filter { id -> wireId(id)?.let { it in docs } ?: false }.toSet()
    }

    /**
     * The sync/e2e Android driver sets these system properties in the app process before it starts the activity
     * (sync/e2e/README.md «Test-environment substitutes»): `mochila.sync.e2e=1`, `mochila.sync.port`,
     * `mochila.sync.endpoint` (this device's advertised endpoint), `mochila.sync.peerEndpoint` (where the paired device
     * listens), `mochila.sync.freeMB` and `mochila.sync.diagnostics`. Debuggable builds only.
     */
    private fun applyE2eProperties() {
        if (System.getProperty("mochila.sync.e2e") != "1") return
        E2e.active = true
        System.getProperty("mochila.sync.port")?.toIntOrNull()?.takeIf { it in 1..65535 }?.let { E2e.listenPort = it }
        System.getProperty("mochila.sync.endpoint")?.let { parseEndpoint(it) }?.let { E2e.endpoint = it }
        System.getProperty("mochila.sync.peerEndpoint")?.let { parseEndpoint(it) }?.let { E2e.peerEndpoint = it }
        System.getProperty("mochila.sync.freeMB")?.toLongOrNull()?.let { freeSpace?.override = it * 1_000_000 }
        System.getProperty("mochila.sync.diagnostics")?.takeIf { it.isNotEmpty() }?.let { E2e.diagnostics = it }
    }

    /** A scanned QR as a pairing method, or null when it is not a pairing code for this app. */
    fun decodeQr(text: String): SyncPairingMethod? =
        runCatching { SyncPairingMethod.ScannedQr(SyncPairingUri.decode(text, APP)) }.getOrNull()

    internal fun parseEndpoint(text: String): SyncEndpoint? {
        val colon = text.lastIndexOf(':')
        if (colon <= 0) return null
        val port = text.substring(colon + 1).toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
        return SyncEndpoint(text.substring(0, colon), port)
    }

    private fun deviceName(context: Context): String =
        Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL

    /** This device's IPv4 addresses on up interfaces (Wi-Fi, hotspot), private ranges first. Never loopback. */
    private fun localEndpoints(port: Int): List<SyncEndpoint> = runCatching {
        NetworkInterface.getNetworkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback }
            .flatMap { it.inetAddresses.toList() }
            .filterIsInstance<Inet4Address>()
            .filter { !it.isLoopbackAddress && !it.isLinkLocalAddress }
            .sortedBy { if (it.isSiteLocalAddress) 0 else 1 }
            .mapNotNull { it.hostAddress }
            .distinct()
            .map { SyncEndpoint(it, port) }
    }.getOrDefault(emptyList())

    /** Consent and pause per library, in the app's preferences (read before anything else of sync exists). */
    private class PreferenceSettings(private val context: Context) : SyncLifecycleSettings {
        private val prefs get() = context.getSharedPreferences("libreta-sync", Context.MODE_PRIVATE)
        private fun key(name: String) = name + ":" + LibraryConfig.root(context).path

        override fun consent() = prefs.getBoolean(key("consent"), false)
        override fun setConsent(granted: Boolean) { prefs.edit().putBoolean(key("consent"), granted).apply() }
        override fun paused() = prefs.getBoolean(key("paused"), false)
        override fun setPaused(paused: Boolean) { prefs.edit().putBoolean(key("paused"), paused).apply() }
    }
}
