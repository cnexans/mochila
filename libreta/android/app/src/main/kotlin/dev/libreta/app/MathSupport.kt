package dev.libreta.app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import androidx.javascriptengine.IsolateStartupParameters
import androidx.javascriptengine.JavaScriptIsolate
import androidx.javascriptengine.JavaScriptSandbox
import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.MathEngine
import dev.libreta.core.MathTypesetter
import dev.libreta.core.json
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * MathJax on Android (docs/SPEC.md "Math"): the shared bundle `shared/mathjax/mathjax-tex-svg.js` (packaged as the
 * asset `mathjax/mathjax-tex-svg.js`) runs in an isolated `androidx.javascriptengine` sandbox — no DOM, no network —
 * and the core's [MathTypesetter] is installed over it. Where the sandbox is not available a hidden WebView runs the
 * same bundle. Formulas keep their cached SVG, so rendering never needs the engine.
 */
object MathSupport {
    const val BUNDLE_ASSET = "mathjax/mathjax-tex-svg.js"

    private val _ready = MutableStateFlow(false)
    val ready: StateFlow<Boolean> = _ready

    /** Which engine runs MathJax: "sandbox", "webview" or null while starting / when none could start. */
    @Volatile
    var engineName: String? = null
        private set

    @Volatile
    private var started = false
    private val executor = Executors.newSingleThreadExecutor { r -> Thread(r, "libreta-mathjax").apply { isDaemon = true } }

    fun install(context: Context) {
        if (started) return
        started = true
        val app = context.applicationContext
        executor.execute {
            val engine = runCatching { SandboxEngine.start(app) }.getOrNull()
            if (engine != null) {
                installEngine(engine, "sandbox")
            } else {
                Handler(Looper.getMainLooper()).post { WebViewEngine.start(app) { installEngine(it, "webview") } }
            }
        }
    }

    /** The running engine (raw `LibretaMath.typeset` JSON), null until [ready]. */
    @Volatile
    var engine: MathEngine? = null
        private set

    private fun installEngine(engine: MathEngine, name: String) {
        this.engine = engine
        MathTypesetter.shared = MathTypesetter(engine)
        engineName = name
        _ready.value = true
    }

    /** Waits (up to `timeoutMs`) for the engine; false when it is not available. */
    suspend fun awaitReady(timeoutMs: Long = 15_000): Boolean =
        withTimeoutOrNull(timeoutMs) { ready.first { it } } ?: false

    /** `LibretaMath.typeset(tex, display)` as a JavaScript expression (arguments as JSON literals). */
    fun call(tex: String, display: Boolean): String =
        "LibretaMath.typeset(" + CanonicalJson.string(tex.json) + "," + display + ")"

    private fun errorJson(message: String) = CanonicalJson.string(JsonValue.Obj(mapOf("error" to message.json)))

    /** The sandbox (a separate process with V8). */
    private class SandboxEngine(private val sandbox: JavaScriptSandbox, private val isolate: JavaScriptIsolate) : MathEngine {
        override fun typeset(tex: String, display: Boolean): String = try {
            isolate.evaluateJavaScriptAsync(call(tex, display)).get(20, TimeUnit.SECONDS)
        } catch (e: Exception) {
            errorJson("MathJax no respondió")
        }

        companion object {
            fun start(context: Context): SandboxEngine? {
                if (!JavaScriptSandbox.isSupported()) return null
                val sandbox = JavaScriptSandbox.createConnectedInstanceAsync(context).get(30, TimeUnit.SECONDS)
                // The bundle is ~1.8 MB: it needs evaluation without the binder transaction limit.
                if (!sandbox.isFeatureSupported(JavaScriptSandbox.JS_FEATURE_EVALUATE_WITHOUT_TRANSACTION_LIMIT)) {
                    sandbox.close()
                    return null
                }
                val params = IsolateStartupParameters()
                if (sandbox.isFeatureSupported(JavaScriptSandbox.JS_FEATURE_ISOLATE_MAX_HEAP_SIZE)) {
                    params.maxHeapSizeBytes = 256L * 1024 * 1024
                }
                val isolate = sandbox.createIsolate(params)
                val bundle = context.assets.open(BUNDLE_ASSET).use { it.readBytes().toString(Charsets.UTF_8) }
                isolate.evaluateJavaScriptAsync("$bundle\n;typeof LibretaMath").get(60, TimeUnit.SECONDS)
                    .takeIf { it == "object" } ?: run { isolate.close(); sandbox.close(); return null }
                return SandboxEngine(sandbox, isolate)
            }
        }
    }

    /**
     * Fallback: a hidden WebView loading the bundle from the app's assets. It never reaches the network: network loads
     * are blocked and every request that is not an app asset is answered empty (the app holds INTERNET only for the
     * consented handwriting model download).
     */
    private class WebViewEngine(private val web: WebView) : MathEngine {
        private val main = Handler(Looper.getMainLooper())

        override fun typeset(tex: String, display: Boolean): String {
            if (Looper.myLooper() == Looper.getMainLooper()) return errorJson("MathJax no respondió")
            val result = AtomicReference<String?>(null)
            val done = CountDownLatch(1)
            main.post {
                web.evaluateJavascript(call(tex, display)) { value ->
                    // evaluateJavascript hands back the result as a JSON literal (a quoted string here).
                    result.set(runCatching { JsonValue.parse(value).stringValue }.getOrNull())
                    done.countDown()
                }
            }
            if (!done.await(20, TimeUnit.SECONDS)) return errorJson("MathJax no respondió")
            return result.get() ?: errorJson("MathJax no respondió")
        }

        companion object {
            @SuppressLint("SetJavaScriptEnabled")
            fun start(context: Context, ready: (MathEngine) -> Unit) {
                val web = runCatching { WebView(context) }.getOrNull() ?: return
                web.settings.javaScriptEnabled = true
                web.settings.blockNetworkLoads = true
                web.settings.allowContentAccess = false
                web.webViewClient = object : android.webkit.WebViewClient() {
                    override fun shouldInterceptRequest(view: WebView, request: android.webkit.WebResourceRequest): android.webkit.WebResourceResponse? =
                        if (request.url.toString().startsWith("file:///android_asset/")) null
                        else android.webkit.WebResourceResponse("text/plain", "utf-8", 403, "Sin red", emptyMap(), java.io.ByteArrayInputStream(ByteArray(0)))

                    override fun onPageFinished(view: WebView, url: String?) {
                        view.evaluateJavascript("typeof LibretaMath") { v ->
                            if (v == "\"object\"") ready(WebViewEngine(view))
                        }
                    }
                }
                val html = "<!doctype html><meta charset=utf-8><script src=\"file:///android_asset/$BUNDLE_ASSET\"></script>"
                web.loadDataWithBaseURL("file:///android_asset/", html, "text/html", "utf-8", null)
            }
        }
    }
}

/**
 * MathJax's messages for formulas that do not typeset (CA7: a TeX error shows its message, under the box while typing
 * and after the source once the box is rendered). The element caches only successful formulas, so the message is
 * typeset again when first needed — off the main thread; there it is only read from this cache.
 */
object MathErrors {
    private val cache = android.util.LruCache<String, String>(512)

    private fun key(tex: String, display: Boolean) = (if (display) "D|" else "I|") + tex

    fun remember(tex: String, display: Boolean, message: String?) {
        cache.put(key(tex, display), message ?: "")
    }

    /** Whether the formula was checked (with or without an error). */
    fun known(tex: String, display: Boolean): Boolean = cache.get(key(tex, display)) != null

    /** The error message of a formula (null when it typesets, or not known yet on the main thread). */
    fun message(tex: String, display: Boolean): String? {
        cache.get(key(tex, display))?.let { return it.ifEmpty { null } }
        if (Looper.myLooper() == Looper.getMainLooper()) return null
        val typesetter = MathTypesetter.shared ?: return null
        val error = runCatching { typesetter.typeset(tex, display) }.exceptionOrNull()
        val message = (error as? dev.libreta.core.MathError)?.message?.takeIf { it.isNotBlank() }
        if (error != null && message == null) return null // the engine failed (not the TeX): try again later
        remember(tex, display, message)
        return message
    }
}
