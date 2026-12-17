package dev.mochila.sync.e2e

import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock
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
 * passes. The steps act on the app's [SyncService], the facade the sync screens call: the same actions as the buttons,
 * with the activity on screen for the screenshots.
 *
 * Test-environment substitutes (debuggable builds only, never product behavior): the QR text is read from the service
 * state and a scanned payload is handed to the service instead of the camera; the controller reads the system
 * properties `mochila.sync.e2e`, `mochila.sync.port`, `mochila.sync.endpoint`, `mochila.sync.freeMB` and
 * `mochila.sync.diagnostics` (set here before the activity starts).
 */
abstract class SyncE2EDriver {
    class StepFailure(message: String) : Exception(message)

    protected val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    protected val context: Context get() = instrumentation.targetContext
    val dir: File get() = File(context.filesDir, "mochila-e2e")
    /** The throwaway library the app is pointed at (copied out by the orchestrator from files/mochila-e2e/library). */
    val libraryRoot: File get() = File(dir, "library")
    var config = JSONObject()
        private set

    abstract fun service(): SyncService
    abstract fun decodeQr(text: String): SyncPairingMethod?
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
        var seq = 1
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
                try {
                    answer.put("out", perform(step, cmd.optJSONObject("args") ?: JSONObject(), timeout)).put("ok", true)
                } catch (e: Throwable) {
                    answer.put("ok", false).put("error", e.message ?: e.toString())
                }
                if (step != "quit") {
                    val shot = "$seq-$step.png"
                    screenshot(shot)
                    answer.put("screenshot", shot)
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
        val hooks = mapOf("port" to "mochila.sync.port", "endpoint" to "mochila.sync.endpoint", "freeMB" to "mochila.sync.freeMB")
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
            act(SyncServiceAction.SetEnabled(true))
            await(15_000, "sync on") { it.consent.takeIf { c -> c == SyncConsentState.ON } }
            JSONObject()
        }
        "showQR" -> {
            act(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
            val qr = await(30_000, "QR shown") { it.pairing as? SyncPairingState.ShowingQr }
            JSONObject().put("payload", qr.qrText)
        }
        "injectQR" -> {
            val method = decodeQr(a.optString("payload")) ?: throw StepFailure("the payload is not a pairing code for this app")
            act(SyncServiceAction.StartPairing(method))
            JSONObject()
        }
        "startCode" -> {
            act(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
            val c = await(timeout, "pairing code") { it.pairing as? SyncPairingState.ComparingCode }
            JSONObject().put("code", c.code.digits)
        }
        "confirm" -> confirm(a.optBoolean("accept", true), timeout)
        "peers" -> JSONObject().put("pins", JSONArray(state.devices.map { it.pin.value }.sorted()))
        "offer" -> {
            val p = pin(a.optString("peer"))
            markBaseline(p)
            if (state.proposals.none { it.peer == p }) act(SyncServiceAction.EditSelection(p))
            val title = a.optString("title")
            val item = proposal(p, 30_000).outgoing.firstOrNull { it.title == title }
                ?: throw StepFailure("«$title» is not offered in «Qué sincronizar»")
            if (!item.selected) act(SyncServiceAction.ToggleSelection(p, item.id, false))
            // The capacity lines «Qué sincronizar» shows before approval (same text as the Apple screens).
            val ready = runCatching { await(10_000, "capacity") { s -> s.proposals.firstOrNull { it.peer == p }?.takeIf { it.local != null } } }
                .getOrNull() ?: proposal(p, 1_000)
            val capacity = JSONArray()
            for (c in listOfNotNull(ready.local, ready.remote)) {
                capacity.put(JSONObject().put("ready", c.ready)
                    .put("text", "${c.deviceName} · A descargar ${c.downloadMB} MB · Necesita ${c.peakMB} MB · Libres ${c.freeMB} MB"))
            }
            if (!ready.canApprove && ready.local != null) {
                JSONObject().put("capacity", capacity).put("blocked", true) // «Sin espacio»: nothing is approved
            } else {
                act(SyncServiceAction.ApproveSelection(p))
                JSONObject().put("capacity", capacity)
            }
        }
        "pause" -> {
            val want = a.optBoolean("paused", true)
            act(SyncServiceAction.SetPaused(want))
            await(10_000, if (want) "paused" else "resumed") { s -> s.paused.takeIf { it == want } }
            JSONObject().put("paused", want)
        }
        "accept" -> {
            val p = pin(a.optString("peer"))
            markBaseline(p)
            await(timeout, "selection proposed by the other device") { s ->
                s.proposals.firstOrNull { it.peer == p && (it.approvedRemotely || it.incoming.any { i -> i.selected }) }
            }
            act(SyncServiceAction.ApproveSelection(p))
            JSONObject()
        }
        "syncNow" -> {
            val p = pin(a.optString("peer"))
            markBaseline(p)
            act(SyncServiceAction.SyncNow(p))
            JSONObject()
        }
        "waitUpToDate" -> {
            val p = pin(a.optString("peer"))
            val allowPending = a.optBoolean("allowPending", false)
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
            act(SyncServiceAction.RevokeAll(pin(a.optString("peer"))))
            JSONObject()
        }
        "status" -> JSONObject().put("title", device(pin(a.optString("peer"))).status.toString())
        "seed", "edit" -> {
            val ops = a.optJSONArray("ops") ?: JSONArray()
            for (i in 0 until ops.length()) {
                val op = ops.getJSONArray(i)
                apply((0 until op.length()).map { op.getString(it) })
            }
            JSONObject()
        }
        "screenshot", "quit" -> JSONObject()
        else -> throw StepFailure("unknown step $step")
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
        if (reached is SyncPairingState.ComparingCode || reached is SyncPairingState.ApprovingPeer) act(SyncServiceAction.ConfirmCode(accept))
        val done = await(timeout, "paired") { s ->
            s.pairing.takeIf { it is SyncPairingState.Paired || it is SyncPairingState.Failed }
                ?: s.pairing.takeIf { s.devices.isNotEmpty() && it == SyncPairingState.Idle }
        }
        if (done is SyncPairingState.Failed) throw StepFailure("pairing failed: ${done.error.code.name} ${done.error.message}")
        return JSONObject().put("code", code)
    }
}
