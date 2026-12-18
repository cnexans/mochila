package dev.mochila.sync.e2e

import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.ComposeTestRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.assertIsOn
import androidx.test.platform.app.InstrumentationRegistry
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncProposalState
import dev.mochila.sync.SyncService
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.SyncServiceState
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Device side of the e2e step protocol (sync/e2e/README.md «Step protocol») for the Android apps of Libreta and Lienzo.
 * Compiled into each app's androidTest source set (app/build.gradle.kts adds sync/e2e/android); each app's
 * `SyncE2ESteps#session` subclasses it with the app's service, QR decoder, library location and edit operations.
 *
 * The orchestrator writes `files/mochila-e2e/config.json` and `cmd-<n>.json` through `run-as` and reads `done-<n>.json`
 * and `shots/<n>-<step>.png` back. Outside the harness (no config, or no `-e mochilaE2E 1`) the test does nothing and
 * passes. The steps press the Compose sync screens' own controls (test tags `sync.*`, through the session test's
 * [compose] rule): «Mis dispositivos», «Activar», «Vincular dispositivo» → «Mostrar código QR», the pairing approval,
 * «Elegir contenido»/«Editar», the selection rows, «Revisar acceso» → «Aprobar», «Pausar», «Sincronizar ahora» and
 * «Quitar acceso». A control that is missing fails the step (a UI defect, not a harness detail). The service state is
 * read only for assertions and answers (QR text, capacity lines, status), and the screenshot shows the sync screen the
 * step acted on.
 *
 * Test-environment substitutes (debuggable builds only, never product behavior): the QR text is read from the service
 * state and a scanned payload is handed to the service instead of the camera; the controller reads the system
 * properties `mochila.sync.e2e`, `mochila.sync.port`, `mochila.sync.endpoint`, `mochila.sync.peerEndpoint`, `mochila.sync.freeMB` and
 * `mochila.sync.diagnostics` (set here before the activity starts).
 */
abstract class SyncE2EDriver {
    class StepFailure(message: String) : Exception(message)

    private companion object {
        const val SCREENSHOT_SETTLE_MS = 1_000L
        const val SYNC_NOW_ATTEMPTS = 3
    }

    protected val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    protected val context: Context get() = instrumentation.targetContext
    val dir: File get() = File(context.filesDir, "mochila-e2e")
    /** The throwaway library the app is pointed at (copied out by the orchestrator from files/mochila-e2e/library). */
    val libraryRoot: File get() = File(dir, "library")
    var config = JSONObject()
        private set

    abstract fun service(): SyncService
    abstract fun decodeQr(text: String): SyncPairingMethod?
    /** The session test's `createEmptyComposeRule()`: finds the launched activity's sync screens. */
    abstract val compose: ComposeTestRule
    /** Shows «Mis dispositivos» the app's own way (Libreta: the drawer entry; Lienzo: the Dispositivos tab). */
    abstract fun openDevices()
    /** Points the app at [libraryRoot] and starts its activity. */
    abstract fun launch()
    abstract fun finish()
    /** One operation in the subset of the app's CLI syntax the scenarios use (README.md «Edits»). */
    abstract fun apply(op: List<String>)

    /** Whether the harness started this instrumentation (`-e mochilaE2E 1` and a config pushed by the orchestrator). */
    val active: Boolean
        get() = InstrumentationRegistry.getArguments().getString("mochilaE2E") == "1" && File(dir, "config.json").exists()

    fun run() {
        if (!active) return
        config = JSONObject(File(dir, "config.json").readText())
        File(dir, "shots").mkdirs()
        libraryRoot.mkdirs()
        applyHooks()
        val readyError = runCatching { launch() }.exceptionOrNull()
        write("ready.json", JSONObject().put("ok", readyError == null).put("platform", "android")
            .put("error", readyError?.toString() ?: JSONObject.NULL))
        val idleMillis = config.optLong("idleSeconds", 3600) * 1000
        // After an orchestrator restart (AdbSide._relaunch) the numbering goes on where the old session stopped.
        var seq = config.optInt("firstSeq", 1)
        try {
            while (true) {
                val file = File(dir, "cmd-$seq.json")
                val end = SystemClock.uptimeMillis() + idleMillis
                while (!file.exists()) {
                    if (SystemClock.uptimeMillis() > end) return
                    Thread.sleep(200)
                }
                val cmd = JSONObject(file.readText())
                val step = cmd.optString("step")
                val timeout = (cmd.optDouble("timeout", 120.0) * 1000).toLong()
                val answer = JSONObject().put("seq", seq).put("step", step)
                shotPrefix = "$seq-$step"
                stepShots.clear()
                try {
                    answer.put("out", perform(step, cmd.optJSONObject("args") ?: JSONObject(), timeout)).put("ok", true)
                } catch (e: Throwable) {
                    answer.put("ok", false).put("error", e.message ?: e.toString())
                }
                if (step != "quit") {
                    val shot = "$seq-$step.png"
                    screenshot(shot)
                    answer.put("screenshot", shot)
                    if (stepShots.isNotEmpty()) answer.put("screenshots", JSONArray(stepShots))
                }
                write("done-$seq.json", answer)
                if (step == "quit") return
                seq++
            }
        } finally {
            runCatching { finish() }
        }
    }

    private fun applyHooks() {
        System.setProperty("mochila.sync.e2e", "1")
        val hooks = mapOf("port" to "mochila.sync.port", "endpoint" to "mochila.sync.endpoint",
            "peerEndpoint" to "mochila.sync.peerEndpoint", "freeMB" to "mochila.sync.freeMB")
        for ((key, property) in hooks) if (config.has(key) && !config.isNull(key)) System.setProperty(property, config.get(key).toString())
        // Relative to the app's data directory (files/mochila-e2e/diagnostics.log).
        config.optString("diagnostics").takeIf { it.isNotEmpty() }?.let {
            System.setProperty("mochila.sync.diagnostics", File(context.filesDir.parentFile, it).path)
        }
    }

    private fun write(name: String, json: JSONObject) {
        val tmp = File(dir, "$name.tmp")
        tmp.writeText(json.toString())
        tmp.renameTo(File(dir, name))
    }

    fun screenshot(name: String) {
        // The emulator's display lags the composition (software GPU): without settling, a step's PNG showed the screen
        // of the step before (B's «Qué sincronizar» after approving, the device list before it).
        runCatching { compose.waitForIdle() }
        instrumentation.waitForIdleSync()
        Thread.sleep(SCREENSHOT_SETTLE_MS)
        val bitmap = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(dir, "shots/$name").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    // Steps

    private val state: SyncServiceState get() = service().state.value

    private fun act(action: SyncServiceAction) = runBlocking { service().perform(action) }

    private fun <T : Any> await(timeoutMs: Long, what: String, probe: (SyncServiceState) -> T?): T {
        val end = SystemClock.uptimeMillis() + timeoutMs
        while (true) {
            probe(state)?.let { return it }
            if (SystemClock.uptimeMillis() > end) throw StepFailure("$what: not reached in ${timeoutMs / 1000} s")
            Thread.sleep(200)
        }
    }

    private fun pin(s: String) = Sha256Hex.parse(s) ?: throw StepFailure("not a peer pin")

    // Compose UI: the sync screens' controls by test tag

    protected fun exists(tag: String): Boolean =
        runCatching { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty() }.getOrDefault(false)

    private fun node(tag: String, timeoutMs: Long = 15_000): SemanticsNodeInteraction {
        val found = runCatching { compose.waitUntil(timeoutMs) { exists(tag) } }.isSuccess
        if (!found) throw StepFailure("$tag did not appear in ${timeoutMs / 1000} s")
        return compose.onAllNodes(hasTestTag(tag))[0]
    }

    /** Scrolls the control into view (the sync content scrolls) and presses it. */
    protected fun press(tag: String, timeoutMs: Long = 15_000) {
        val n = node(tag, timeoutMs)
        runCatching { n.performScrollTo() }
        n.performClick()
        compose.waitForIdle()
    }

    /** A round is running for [p]: the progress bar («Mantené ambas apps abiertas») replaces «Sincronizar ahora». */
    private fun roundRunning(p: Sha256Hex): Boolean =
        exists("sync.progress") || state.devices.firstOrNull { it.pin == p }?.status is SyncDeviceSummary.Status.Syncing

    /**
     * «Sincronizar ahora», tolerant of the auto round that starts on resume: the status screen recomposes and
     * `sync.now` disappears (or detaches mid-click, «node is no longer in the tree») while a round runs. A running
     * round counts as the requested one (markBaseline already took the byte and contact baseline); otherwise the press
     * is retried up to [SYNC_NOW_ATTEMPTS] times after the UI settles.
     */
    private fun syncNowOnScreen(p: Sha256Hex): JSONObject {
        var last: Throwable? = null
        repeat(SYNC_NOW_ATTEMPTS) { attempt ->
            if (roundRunning(p)) return JSONObject().put("roundInProgress", true)
            val pressed = runCatching { press("sync.now", if (attempt == 0) 15_000 else 5_000) }
            if (pressed.isSuccess) return JSONObject().put("attempts", attempt + 1)
            last = pressed.exceptionOrNull()
            runCatching { compose.waitForIdle() }
        }
        if (roundRunning(p)) return JSONObject().put("roundInProgress", true)
        throw StepFailure("«Sincronizar ahora» could not be pressed in $SYNC_NOW_ATTEMPTS attempts: ${last?.message}")
    }

    private fun openDevice(p: Sha256Hex) {
        openDevices()
        press("sync.device.${p.value.take(8)}")
    }

    /** The selection row `sync.item.<in|out>.<title>`, ticked (a tap toggles it). */
    private fun tick(incoming: Boolean, title: String) {
        val tag = "sync.item.${if (incoming) "in" else "out"}.$title"
        val row = node(tag)
        runCatching { row.performScrollTo() }
        if (!isOn(tag)) {
            row.performClick()
            compose.waitForIdle()
        }
        // Polls like the Apple driver's ensureSelected: the toggle reaches the row through the controller's state, so
        // one check right after waitForIdle can still read the old value (fix-3: android-android/ba was ticked 2 s late).
        if (!waitOn(tag, true, 5_000)) throw StepFailure("«$title» did not stay selected in «Qué sincronizar»")
    }

    private fun isOn(tag: String): Boolean = runCatching { compose.onAllNodes(hasTestTag(tag))[0].assertIsOn() }.isSuccess

    /** Polls the row's toggle state until it reads [on] or [timeoutMs] pass. */
    private fun waitOn(tag: String, on: Boolean, timeoutMs: Long): Boolean {
        val end = SystemClock.uptimeMillis() + timeoutMs
        while (true) {
            runCatching { compose.waitForIdle() }
            if (exists(tag) && isOn(tag) == on) return true
            if (SystemClock.uptimeMillis() > end) return false
            SystemClock.sleep(100)
        }
    }

    /**
     * Ticks [title] in the open draft, reads the capacity lines and approves. With a device short of space («Sin
     * espacio») it answers `blocked` without approving; with `reduce` it first unticks the document again (PRD «reduce
     * the selection and retry») and answers in `reduced` whether approval came back. A blocked or failed offer presses
     * «Cancelar» (sync.selection.cancel) so the draft does not stay open: an open draft does not list items created
     * after it opened, and the next offer (the conflict) would not find its document (fix-3). Like the Apple driver.
     */
    private fun offer(p: Sha256Hex, title: String, reduce: Boolean): JSONObject {
        try {
            proposal(p, 30_000).outgoing.firstOrNull { it.title == title }
                ?: throw StepFailure("«$title» is not offered in «Qué sincronizar»")
            tick(incoming = false, title)
            val ready = withCapacity(p)
            snap("selection")
            if (ready.canApprove || ready.local == null) {
                approveOnScreen()
                return JSONObject().put("capacity", capacityOf(ready))
            }
            val out = JSONObject().put("capacity", capacityOf(ready)).put("blocked", true) // «Sin espacio»: nothing approved
            if (reduce) {
                val tag = "sync.item.out.$title"
                if (isOn(tag)) {
                    runCatching { compose.onAllNodes(hasTestTag(tag))[0].performScrollTo() }
                    compose.onAllNodes(hasTestTag(tag))[0].performClick()
                }
                waitOn(tag, false, 5_000)
                val after = runCatching {
                    await(10_000, "approval after reducing") { s -> s.proposals.firstOrNull { it.peer == p }?.takeIf { it.canApprove } }
                }.getOrNull() ?: proposal(p, 1_000)
                snap("reduced")
                out.put("reduced", JSONObject().put("capacity", capacityOf(after)).put("blocked", !after.canApprove))
            }
            cancelSelection()
            return out
        } catch (e: Exception) {
            cancelSelection()
            throw e
        }
    }

    /** «Cancelar» on an open draft, if it is still on screen (never fails the step by itself). */
    private fun cancelSelection() {
        runCatching { if (exists("sync.selection.cancel")) press("sync.selection.cancel", 2_000) }
    }

    /** «Revisar acceso» → «Aprobar» (an empty selection saves directly, without the dialog). */
    private fun approveOnScreen() {
        press("sync.approve")
        if (runCatching { compose.waitUntil(5_000) { exists("sync.confirm") } }.isSuccess) press("sync.confirm")
    }

    private fun capacityOf(p: SyncProposalState): JSONArray {
        val capacity = JSONArray()
        for (c in listOfNotNull(p.local, p.remote)) {
            capacity.put(JSONObject().put("ready", c.ready)
                .put("text", "${c.deviceName} · A descargar ${c.downloadMB} MB · Necesita ${c.peakMB} MB · Libres ${c.freeMB} MB"))
        }
        return capacity
    }

    /** The proposal once both capacity lines are known (or after 10 s, whatever is there). */
    private fun withCapacity(p: Sha256Hex): SyncProposalState =
        runCatching { await(10_000, "capacity") { s -> s.proposals.firstOrNull { it.peer == p }?.takeIf { it.local != null && it.remote != null } } }
            .getOrNull() ?: proposal(p, 1_000)

    /** Extra screenshots taken in the middle of the running step (`<seq>-<step>-<label>.png`), before it acts. */
    private var shotPrefix = ""
    private val stepShots = mutableListOf<String>()

    private fun snap(label: String) {
        val name = "$shotPrefix-$label.png"
        screenshot(name)
        stepShots += name
    }

    /**
     * The peer's last contact when this side last started or saw a round (offer, accept, syncNow, waitUpToDate). The
     * status reads «Al día» whenever a grant is active, so `waitUpToDate` also waits for a session that ended after
     * the baseline; otherwise it returned on the stale status before the triggered round had run.
     */
    private val contactBaseline = HashMap<Sha256Hex, Long?>()

    private fun markBaseline(p: Sha256Hex) {
        contactBaseline[p] = state.devices.firstOrNull { it.pin == p }?.lastContactMillis
    }

    private fun roundSinceBaseline(p: Sha256Hex, d: SyncDeviceSummary): Boolean {
        if (!contactBaseline.containsKey(p)) return true
        val last = d.lastContactMillis ?: return false
        val base = contactBaseline[p] ?: return true
        return last > base
    }

    private fun device(p: Sha256Hex): SyncDeviceSummary =
        state.devices.firstOrNull { it.pin == p } ?: throw StepFailure("no paired device ${p.value.take(8)}")

    private fun proposal(p: Sha256Hex, timeoutMs: Long): SyncProposalState =
        await(timeoutMs, "selection with ${p.value.take(8)}") { s -> s.proposals.firstOrNull { it.peer == p } }

    private fun perform(step: String, a: JSONObject, timeout: Long): JSONObject = when (step) {
        "enable" -> {
            openDevices()
            if (state.consent != SyncConsentState.ON) press("sync.enable")
            await(15_000, "sync on") { it.consent.takeIf { c -> c == SyncConsentState.ON } }
            node("sync.pair", 15_000)
            JSONObject()
        }
        "showQR" -> {
            openDevices()
            press("sync.pair")
            press("sync.pair.showQr")
            val qr = await(30_000, "QR shown") { it.pairing as? SyncPairingState.ShowingQr }
            node("sync.qr", 15_000)
            JSONObject().put("payload", qr.qrText)
        }
        "injectQR" -> {
            // Emulators have no camera: the pairing screen is opened, then the scanned payload is handed to the service.
            openDevices()
            press("sync.pair")
            val method = decodeQr(a.optString("payload")) ?: throw StepFailure("the payload is not a pairing code for this app")
            act(SyncServiceAction.StartPairing(method))
            JSONObject()
        }
        "startCode" -> {
            openDevices()
            press("sync.pair")
            press("sync.pair.code")
            val c = await(timeout, "pairing code") { it.pairing as? SyncPairingState.ComparingCode }
            JSONObject().put("code", c.code.digits)
        }
        "confirm" -> confirm(a.optBoolean("accept", true), timeout)
        "peers" -> JSONObject().put("pins", JSONArray(state.devices.map { it.pin.value }.sorted()))
        "awaiting" -> {
            // One proposer after pairing: whether this side waits for the peer to choose, as its screen says.
            val p = pin(a.optString("peer"))
            openDevice(p)
            val waiting = p in state.awaitingProposal && runCatching { node("sync.awaiting", 5_000) }.isSuccess
            snap("awaiting")
            JSONObject().put("waiting", waiting)
        }
        "offer" -> {
            val p = pin(a.optString("peer"))
            markBaseline(p)
            openDevice(p)
            if (state.proposals.none { it.peer == p }) {
                // The waiting side ends the wait with its own draft («Elegir desde este dispositivo»).
                press(listOf("sync.awaiting.choose", "sync.choose").firstOrNull { exists(it) } ?: "sync.edit")
            }
            offer(p, a.optString("title"), a.optBoolean("reduce", false))
        }
        "pause" -> {
            val want = a.optBoolean("paused", true)
            openDevice(pin(a.optString("peer")))
            if (state.paused != want) press("sync.pause")
            await(10_000, if (want) "paused" else "resumed") { s -> s.paused.takeIf { it == want } }
            JSONObject().put("paused", want)
        }
        "accept" -> accept(pin(a.optString("peer")), a.optString("title"), timeout)
        "syncNow" -> {
            val p = pin(a.optString("peer"))
            markBaseline(p)
            openDevice(p)
            if (a.optBoolean("optional", false) && runCatching { compose.waitUntil(5_000) { exists("sync.now") } }.isFailure) {
                JSONObject().put("skipped", true) // nothing shared: «Elegir contenido» instead of «Sincronizar ahora»
            } else {
                syncNowOnScreen(p)
            }
        }
        "waitUpToDate" -> {
            val p = pin(a.optString("peer"))
            val allowPending = a.optBoolean("allowPending", false)
            openDevice(p)
            val status = await(timeout, "«Al día» after a round") { _ ->
                val d = device(p)
                d.status.takeIf {
                    (it == SyncDeviceSummary.Status.UpToDate && (allowPending || roundSinceBaseline(p, d))) ||
                        (allowPending && (it is SyncDeviceSummary.Status.Pending || it == SyncDeviceSummary.Status.NoSelection))
                }
            }
            markBaseline(p)
            JSONObject().put("title", status.toString())
        }
        "revoke" -> {
            val p = pin(a.optString("peer"))
            openDevice(p)
            press("sync.revoke")
            press("sync.confirm")
            await(15_000, "access removed") { _ -> device(p).takeIf { it.documents == 0 } }
            JSONObject()
        }
        "status" -> {
            val p = pin(a.optString("peer"))
            openDevice(p)
            JSONObject().put("title", device(p).status.toString())
        }
        "seed", "edit" -> {
            val ops = a.optJSONArray("ops") ?: JSONArray()
            for (i in 0 until ops.length()) {
                val op = ops.getJSONArray(i)
                apply((0 until op.length()).map { op.getString(it) })
            }
            JSONObject()
        }
        "reviews" -> {
            // The «Revisar versiones» cards on the device's screen (the state the cards render).
            val p = pin(a.optString("peer"))
            openDevice(p)
            runCatching { await(minOf(timeout, 30_000), "a review") { s -> s.reviews.takeIf { it.isNotEmpty() } } }
            snap("reviews")
            JSONObject().put("titles", JSONArray(state.reviews.map { "Revisar versiones · ${it.title}" }))
        }
        "resolve" -> {
            // «Revisar versiones» → a version (`mine`: this device, `theirs`: the other one, `both`) → «Aplicar decisión».
            val p = pin(a.optString("peer"))
            val title = a.optString("title")
            openDevice(p)
            val review = await(timeout, "a review of «$title» ready to decide (not «Esperando la otra versión»)") { s ->
                s.reviews.firstOrNull { it.title == title && !it.waiting }
            }
            press(when (a.optString("choice")) {
                "mine" -> "sync.review.local"
                "theirs" -> "sync.review.remote"
                "both" -> "sync.review.both"
                else -> throw StepFailure("unknown review choice ${a.optString("choice")}")
            })
            snap("review")
            press("sync.review.apply")
            await(minOf(timeout, 60_000), "the review closed") { s -> s.reviews.none { it.id == review.id }.takeIf { it } }
            JSONObject().put("resolved", true)
        }
        // The instrumentation runs in the app's process, so it cannot restart the app it drives: the orchestrator does
        // (AdbSide._relaunch: «quit», `am force-stop`, a new session). Reaching this means an older orchestrator.
        "relaunch" -> JSONObject().put("skipped", "the app cannot restart under its own instrumentation")
        "screenshot", "quit" -> JSONObject()
        else -> throw StepFailure("unknown step $step")
    }

    /**
     * Approves the other device's proposal on «Qué sincronizar»: the offered item stays ticked, the capacity lines are
     * read (screenshot before approving), «Sin espacio» answers `blocked` without approving, and the step ends only
     * when the grant is active (no proposal left for the pair).
     */
    private fun accept(p: Sha256Hex, title: String, timeout: Long): JSONObject {
        markBaseline(p)
        await(timeout, "selection proposed by the other device") { s ->
            s.proposals.firstOrNull { it.peer == p && (it.approvedRemotely || it.incoming.any { i -> i.selected }) }
        }
        openDevice(p)
        if (title.isNotEmpty()) tick(incoming = true, title)
        val ready = withCapacity(p)
        snap("selection")
        if (!ready.canApprove && ready.local != null) return JSONObject().put("capacity", capacityOf(ready)).put("blocked", true)
        if (ready.incoming.none { it.selected } && ready.outgoing.none { it.selected }) {
            throw StepFailure("nothing is selected in «Qué sincronizar»: approving would save an empty selection")
        }
        approveOnScreen()
        await(minOf(timeout, 60_000), "the selection active on both sides") { s -> s.proposals.none { it.peer == p }.takeIf { it } }
        return JSONObject().put("capacity", capacityOf(ready))
    }

    /** Approves the other device (the code matches, or the QR peer). A failed pairing becomes the step's error. */
    private fun confirm(accept: Boolean, timeout: Long): JSONObject {
        val reached = await(timeout, "pairing approval") { s ->
            s.pairing.takeIf {
                it is SyncPairingState.ComparingCode || it is SyncPairingState.ApprovingPeer ||
                    it is SyncPairingState.Failed || it is SyncPairingState.Paired
            }
        }
        if (reached is SyncPairingState.Failed) throw StepFailure("pairing failed: ${reached.error.code.name} ${reached.error.message}")
        val code = (reached as? SyncPairingState.ComparingCode)?.code?.digits ?: ""
        when (reached) {
            is SyncPairingState.ApprovingPeer -> press(if (accept) "sync.pair.accept" else "sync.pair.reject")
            is SyncPairingState.ComparingCode -> press(if (accept) "sync.sas.accept" else "sync.sas.reject")
            else -> {}
        }
        val done = await(timeout, "paired") { s ->
            s.pairing.takeIf { it is SyncPairingState.Paired || it is SyncPairingState.Failed }
                ?: s.pairing.takeIf { s.devices.isNotEmpty() && it == SyncPairingState.Idle }
        }
        if (done is SyncPairingState.Failed) throw StepFailure("pairing failed: ${done.error.code.name} ${done.error.message}")
        return JSONObject().put("code", code)
    }
}
