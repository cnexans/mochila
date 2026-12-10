package dev.libreta.app

import dev.libreta.core.HandwritingLayout
import android.os.Handler
import android.os.Looper
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognition
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognitionModel
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognitionModelIdentifier
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognizer
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognizerOptions
import com.google.mlkit.vision.digitalink.recognition.Ink
import com.google.mlkit.vision.digitalink.recognition.RecognitionContext
import com.google.mlkit.vision.digitalink.recognition.WritingArea
import dev.libreta.core.Element
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.StrokePoint
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * The handwriting model of «Escritura a texto» on Android (docs/SPEC.md): ML Kit Digital Ink Recognition, Spanish,
 * on device. Its model (~20 MB) is downloaded once, only after the user accepts the consent dialog («Descargar»):
 * [download] is the ONLY code path of the app that uses the network (NoNetworkTest and NetworkSourceTest pin it).
 * Recognition itself runs offline.
 */
object HandwritingModel {
    enum class State { UNKNOWN, MISSING, DOWNLOADING, READY, FAILED }

    private val _state = MutableStateFlow(State.UNKNOWN)
    val state: StateFlow<State> = _state

    /** Text of the consent dialog (docs/SPEC.md "Escritura a texto", verbatim). */
    const val CONSENT = "Para convertir escritura en texto, Libreta necesita descargar el modelo de escritura en español (20 MB). " +
        "Después funciona sin conexión."

    private val model: DigitalInkRecognitionModel by lazy {
        DigitalInkRecognitionModel.builder(DigitalInkRecognitionModelIdentifier.ES).build()
    }
    private var recognizer: DigitalInkRecognizer? = null

    /**
     * Tests: a recognizer that replaces ML Kit (strokes of one line in reading order → text, null = nothing read),
     * like the Apple tests' `recognizer`.
     */
    @Volatile var override: ((List<List<StrokePoint>>) -> String?)? = null

    /** Tests: behave as if the model were not on the device (whatever an earlier test downloaded). */
    @Volatile var pretendMissing = false
        set(value) {
            field = value
            if (value) _state.value = State.MISSING else refresh()
        }

    val ready: Boolean get() = override != null || _state.value == State.READY

    /** Whether the model is on the device (local check, no network). */
    fun refresh() {
        if (_state.value == State.DOWNLOADING) return
        if (pretendMissing) { _state.value = State.MISSING; return }
        runCatching {
            RemoteModelManager.getInstance().isModelDownloaded(model)
                .addOnSuccessListener { if (_state.value != State.DOWNLOADING) _state.value = if (it) State.READY else State.MISSING }
                .addOnFailureListener { if (_state.value != State.DOWNLOADING) _state.value = State.MISSING }
        }.onFailure { _state.value = State.MISSING }
    }

    /** The consented one-time download (the app's only network access). `done(true)` when the model is ready. */
    fun download(done: (Boolean) -> Unit = {}) {
        if (_state.value == State.READY) { done(true); return }
        _state.value = State.DOWNLOADING
        runCatching {
            RemoteModelManager.getInstance().download(model, DownloadConditions.Builder().build())
                .addOnSuccessListener { _state.value = State.READY; done(true) }
                .addOnFailureListener { e -> android.util.Log.w("Libreta", "handwriting model download failed", e); _state.value = State.FAILED; done(false) }
        }.onFailure { e -> android.util.Log.w("Libreta", "handwriting model download failed", e); _state.value = State.FAILED; done(false) }
    }

    private fun client(): DigitalInkRecognizer = synchronized(this) {
        recognizer ?: DigitalInkRecognition.getClient(DigitalInkRecognizerOptions.builder(model).build()).also { recognizer = it }
    }

    /** One line of handwriting (strokes in reading order) → its text (null when nothing was read). Main thread callers. */
    suspend fun recognizeLine(strokes: List<List<StrokePoint>>, bounds: Rect, preContext: String = ""): String? {
        override?.let { return it(strokes) }
        if (_state.value != State.READY || strokes.isEmpty()) return null
        val ink = Ink.builder()
        // ML Kit wants increasing timestamps across strokes: each stroke starts 80 ms after the previous one ended.
        var t0 = 0L
        for (s in strokes) {
            val b = Ink.Stroke.builder()
            var last = t0
            for (p in s) {
                last = t0 + p.time.toLong()
                b.addPoint(Ink.Point.create((p.x - bounds.x).toFloat(), (p.y - bounds.y).toFloat(), last))
            }
            ink.addStroke(b.build())
            t0 = last + 80
        }
        val context = RecognitionContext.builder().setPreContext(preContext)
            .setWritingArea(WritingArea(bounds.w.toFloat().coerceAtLeast(1f), bounds.h.toFloat().coerceAtLeast(1f))).build()
        return suspendCancellableCoroutine { cont ->
            runCatching {
                client().recognize(ink.build(), context)
                    .addOnSuccessListener { r -> cont.resume(r.candidates.firstOrNull()?.text?.trim()?.takeIf { it.isNotEmpty() }) }
                    .addOnFailureListener { cont.resume(null) }
            }.onFailure { cont.resume(null) }
        }
    }

    /** What was recognized: the text (one line per handwritten line) and the lines it came from. */
    data class Recognition(val text: String, val lines: List<HandwritingLayout.Line>)

    /** Recognizes handwriting line by line (lines from [HandwritingLayout], reading order); null when nothing was read. */
    suspend fun recognize(strokes: List<Element>): Recognition? {
        val lines = HandwritingLayout.lines(strokes)
        val byId = strokes.associateBy { it.id }
        val kept = ArrayList<HandwritingLayout.Line>()
        val out = ArrayList<String>()
        for (line in lines) {
            // Reading order (left to right, as grouped): it reads better than the order the strokes were drawn in
            // (accents, i dots and t bars added after the word; the Hershey fixtures go back and forth).
            val pts = line.strokeIds.mapNotNull { byId[it]?.let(HandwritingLayout::inkPoints) }
            val text = recognizeLine(pts, line.bounds, out.lastOrNull() ?: "") ?: continue
            kept += line
            out += text
        }
        return if (out.isEmpty()) null else Recognition(out.joinToString("\n"), kept)
    }
}

/**
 * The «Escritura a texto» mode of one canvas (the Apple apps' `HandwritingSession`, same rules):
 *
 * - strokes drawn in the mode wait as pending ink; 0.8 s after the last one, or as soon as the pen starts a new line
 *   or another region of the page ([HandwritingLayout.startsNewRegion]), the pending ink is recognized;
 * - while it is recognized the ink stays visible with a shimmer ([onRecognizing]);
 * - the result replaces the ink in place ([EditorModel.replaceInkWithText]), or is inserted into the text box the
 *   writing started in ([EditorModel.insertHandwriting]); when nothing is recognized the ink stays and a message says so;
 * - a scratch-out over typed words deletes them, a vertical bar splits or joins words ([gesture]).
 */
class HandwritingSession(private val model: EditorModel, private val scope: kotlinx.coroutines.CoroutineScope) {
    /** Shimmer over ink being recognized (page id, ink bounds) and its end (rect null). */
    var onRecognizing: (String, Rect?) -> Unit = { _, _ -> }
    /** Pause after the last stroke before the pending ink is recognized. */
    var delayMs = 800L

    private val pending = LinkedHashMap<String, ArrayList<String>>()
    private val targets = HashMap<String, Pair<String, Int?>>()
    private val recognizing = HashMap<String, Rect>()
    private val main = Handler(Looper.getMainLooper())
    /** The pen is writing a stroke of the mode: the pause has not started. */
    private var penIsDown = false
    private val timer = Runnable { if (!penIsDown) flush() }

    val hasPending: Boolean get() = pending.values.any { it.isNotEmpty() }

    private fun strokes(pageId: String, ids: Collection<String>): List<Element> =
        model.loadedElements(pageId).filter { it.id in ids }

    private fun bounds(els: List<Element>): Rect? = els.map { it.bounds }.reduceOrNull { a, b -> a.union(b) }

    /** The pen touches page `pageId` at `point` in the mode (the pause is measured between strokes, not during one). */
    fun penDown(pageId: String, point: Point) {
        main.removeCallbacks(timer)
        penIsDown = true
        for ((other, ids) in pending.toList()) if (other != pageId && ids.isNotEmpty()) flush(other)
        pending[pageId]?.takeIf { it.isNotEmpty() }?.let { ids ->
            val els = strokes(pageId, ids)
            val last = HandwritingLayout.lines(els).maxByOrNull { it.baseline }
            val b = bounds(els)
            if (last != null && b != null && HandwritingLayout.startsNewRegion(b, last.baseline, last.xHeight, point)) flush(pageId)
        }
        if (pending[pageId].isNullOrEmpty()) {
            val t = model.handwritingTarget(pageId, point)
            if (t != null) targets[pageId] = t else targets.remove(pageId)
        }
    }

    /** A finished stroke of the mode: true when it was a gesture over typed text (then it is not stored). */
    fun gesture(pageId: String, points: List<StrokePoint>): Boolean {
        if (!pending[pageId].isNullOrEmpty()) return false
        val g = HandwritingLayout.gesture(points) ?: return false
        return model.applyHandwritingGesture(g, pageId)
    }

    /** The pen lifted without storing a stroke (a tap that selected, a gesture, a cancel): the pause starts again. */
    fun penUp() {
        penIsDown = false
        if (!hasPending) return
        main.removeCallbacks(timer)
        main.postDelayed(timer, delayMs)
    }

    /** A stroke of the mode was stored: it waits for the pause. */
    fun strokeAdded(id: String, pageId: String) {
        pending.getOrPut(pageId) { ArrayList() }.add(id)
        // Stored while the next stroke is being written: the pause starts when that one ends.
        if (penIsDown) return
        main.removeCallbacks(timer)
        main.postDelayed(timer, delayMs)
    }

    /** Recognizes everything pending now (the pause ended, the tool changed, the editor closes). */
    fun flush() {
        main.removeCallbacks(timer)
        for (pageId in pending.keys.toList()) flush(pageId)
    }

    fun flush(pageId: String) {
        val ids = pending.remove(pageId)
        if (ids.isNullOrEmpty()) return
        val target = targets.remove(pageId)
        val els = strokes(pageId, ids)
        val b = bounds(els) ?: return
        if (!HandwritingModel.ready) {
            model.message("Para convertir la escritura, descargá el modelo de escritura: queda como tinta")
            return
        }
        val key = pageId + "#" + ids[0]
        recognizing[key] = b
        onRecognizing(pageId, b)
        scope.launch(Dispatchers.Main) {
            val result = runCatching { HandwritingModel.recognize(els) }.getOrNull()
            recognizing.remove(key)
            onRecognizing(pageId, recognizing.entries.firstOrNull { it.key.startsWith("$pageId#") }?.value)
            // Strokes undone or erased meanwhile are left out.
            val alive = model.loadedElements(pageId).map { it.id }.toSet()
            val still = ids.filter { it in alive }
            if (still.isEmpty()) return@launch
            if (result == null || result.text.isEmpty()) {
                model.message("No se pudo reconocer la escritura: queda como tinta")
                return@launch
            }
            if (target != null && model.loadedElements(pageId).any { it.id == target.first }) {
                model.insertHandwriting(pageId, still, result.text, target.first, target.second)
            } else {
                model.replaceInkWithText(pageId, still, result.text, keepInk = false, knownLines = if (still.size == ids.size) result.lines else null)
            }
        }
    }

    /** Drops the pending ink without recognizing it. */
    fun cancel() {
        main.removeCallbacks(timer)
        penIsDown = false
        pending.clear()
        targets.clear()
    }
}
