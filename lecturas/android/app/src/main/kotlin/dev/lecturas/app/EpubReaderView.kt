package dev.lecturas.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.BlendMode
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.View
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import dev.lecturas.core.EpubBook
import dev.lecturas.core.EpubPoint
import dev.lecturas.core.HighlightAnchor
import dev.lecturas.core.HighlightAnchors
import dev.lecturas.core.Locator
import dev.lecturas.core.TextSelection
import dev.lecturas.core.highlightHex
import dev.libreta.core.JsonValue
import kotlinx.coroutines.launch
import java.io.ByteArrayInputStream
import java.security.SecureRandom
import kotlin.math.abs

/** «Aa» settings of the EPUB reader (docs/SPEC.md «EPUB»), per device. */
object EpubSettings {
    val sizes = listOf(14, 16, 18, 20, 22, 26, 30)
    private val prefs get() = LecturasApp.prefs()
    var fontSize by mutableIntStateOf(18)
    var typeface by mutableStateOf("serif")
    /** «auto» (the default) follows the system: white by day, dark at night (review round 2). */
    var theme by mutableStateOf("auto")
    /** The system is in night mode (set by the reader from the configuration). */
    var night by mutableStateOf(false)
    private var loaded = false

    fun load() {
        if (loaded) return
        loaded = true
        fontSize = prefs.getInt("epubFontSize", 18)
        typeface = prefs.getString("epubTypeface", "serif") ?: "serif"
        theme = prefs.getString("epubTheme", "auto") ?: "auto"
    }

    fun save() = prefs.edit().putInt("epubFontSize", fontSize).putString("epubTypeface", typeface).putString("epubTheme", theme).apply()

    /** The theme the page is drawn with: white, sepia or dark. */
    val effective: String get() = if (theme == "auto") (if (night) "dark" else "white") else theme

    val background: Int get() = when (effective) { "sepia" -> 0xFFF4ECD8.toInt(); "dark" -> 0xFF1E1E20.toInt(); else -> 0xFFFFFFFF.toInt() }
}

@Composable
fun EpubTextSettings(onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss, title = { Text("Texto") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = { EpubSettings.fontSize = EpubSettings.sizes.lastOrNull { it < EpubSettings.fontSize } ?: EpubSettings.fontSize; EpubSettings.save() }) { Text("A−") }
                    Text("${EpubSettings.fontSize} px", Modifier.padding(top = 12.dp))
                    TextButton(onClick = { EpubSettings.fontSize = EpubSettings.sizes.firstOrNull { it > EpubSettings.fontSize } ?: EpubSettings.fontSize; EpubSettings.save() }) { Text("A+") }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LChip("Serif", EpubSettings.typeface == "serif", { EpubSettings.typeface = "serif"; EpubSettings.save() })
                    LChip("Sans", EpubSettings.typeface == "sans", { EpubSettings.typeface = "sans"; EpubSettings.save() })
                }
                @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
                androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    LChip("Automático", EpubSettings.theme == "auto", { EpubSettings.theme = "auto"; EpubSettings.save() })
                    LChip("Blanco", EpubSettings.theme == "white", { EpubSettings.theme = "white"; EpubSettings.save() })
                    LChip("Sepia", EpubSettings.theme == "sepia", { EpubSettings.theme = "sepia"; EpubSettings.save() })
                    LChip("Oscuro", EpubSettings.theme == "dark", { EpubSettings.theme = "dark"; EpubSettings.save() })
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Listo") } },
    )
}

@Composable
fun EpubPageArea(model: ReaderModel) {
    val context = LocalContext.current
    EpubSettings.load()
    EpubSettings.night = androidx.compose.foundation.isSystemInDarkTheme()
    AndroidView(
        factory = {
            EpubReaderView(context, model).apply {
                onToggleChrome = { model.chrome = !model.chrome }
                onStickyTap = { model.openSticky = it }
                onHighlightTap = { model.openHighlight = it }
                tag = "epub-view"
                model.captureEpubPage = { capturePage() }
                model.epubTurn = { turn(it) }
            }
        },
        update = { v ->
            model.jump; model.version; model.tool; model.hits; model.hitIndex
            EpubSettings.fontSize; EpubSettings.typeface; EpubSettings.effective
            v.sync()
        },
        modifier = Modifier.fillMaxSize(),
    )
}

/**
 * The EPUB page area (docs/SPEC.md «EPUB»): one `WebView` showing a spine item paginated by the bundled paginator.
 * Everything it loads comes from `shouldInterceptRequest` on `https://lecturas-epub.invalid/`: the book's manifest
 * items, sanitized by the core, and the app's paginator and fonts; anything else gets an empty 404. Network loads are
 * blocked, file and content access are off, and every served document carries a CSP that allows only the paginator's
 * script (its nonce is random per document). Pages, highlights, search hits, sticky icons and the selection preview
 * are drawn by a native overlay from the paginator's rects; the overlay takes every touch, while TalkBack reads the
 * text through the web view's own accessibility tree (docs/SPEC.md «Accessibility»).
 */
@SuppressLint("ViewConstructor", "SetJavaScriptEnabled")
class EpubReaderView(context: Context, private val model: ReaderModel) : FrameLayout(context) {
    private val density: Float get() = resources.displayMetrics.density
    private val main = Handler(Looper.getMainLooper())
    private val random = SecureRandom()
    var onToggleChrome: () -> Unit = {}
    var onStickyTap: (String) -> Unit = {}
    var onHighlightTap: (String) -> Unit = {}

    private var spine = -1
    private var pageInSpine = 0
    private var pagesInSpine = 1
    private var ready = false
    private var pendingTarget: Locator.Epub? = null
    private var pendingLast = false
    private var settingsKey = ""

    private val web = WebView(context).apply {
        settings.apply {
            javaScriptEnabled = true
            blockNetworkLoads = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = false
            databaseEnabled = false
            setGeolocationEnabled(false)
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            mediaPlaybackRequiresUserGesture = true
            cacheMode = WebSettings.LOAD_NO_CACHE
            builtInZoomControls = false
            setSupportZoom(false)
            safeBrowsingEnabled = false
        }
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
        overScrollMode = View.OVER_SCROLL_NEVER
        // The page text is exposed to TalkBack through the web view's own tree (F15).
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        android.webkit.CookieManager.getInstance().setAcceptCookie(false)
        webViewClient = Client()
    }.also { it.webChromeClient = Chrome() }
    private val overlay = Overlay()
    /** The old page during a turn into another spine item (a screen copy), sliding beside the new one. */
    private val snapshot = android.widget.ImageView(context).apply {
        scaleType = android.widget.ImageView.ScaleType.FIT_XY
        outlineProvider = android.view.ViewOutlineProvider.BOUNDS
        visibility = View.GONE
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        elevation = 6 * resources.displayMetrics.density
    }

    init {
        addView(web, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(snapshot, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(overlay, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        setBackgroundColor(EpubSettings.background)
        web.setBackgroundColor(EpubSettings.background)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        settle?.cancel()
        settle = null
        if (model.captureEpubPage != null) model.captureEpubPage = null
        web.destroy()
    }

    /** The screen page as shown (web content and overlay) and its size in points, for «Enviar página actual». */
    suspend fun capturePage(): Triple<android.graphics.Bitmap, Float, Float>? {
        if (!ready || width <= 0 || height <= 0) return null
        val bmp = PageBand.capture(this) ?: run {
            // No window surface to copy (tests, hidden): draw the views instead.
            val b = android.graphics.Bitmap.createBitmap(width, height, android.graphics.Bitmap.Config.ARGB_8888)
            runCatching { draw(Canvas(b)) }.getOrNull() ?: return null
            b
        }
        return Triple(bmp, width / density, height / density)
    }

    private val epub: EpubBook? get() = model.epub

    // MARK: Serving

    private inner class Client : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse = serve(request)

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true

        override fun onPageFinished(view: WebView, url: String) {
            if (url.startsWith(ORIGIN)) main.post { setup() }
        }
    }

    private fun empty404() = WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))

    /** Called on the WebView's IO thread. */
    private fun serve(r: WebResourceRequest): WebResourceResponse {
        val url = r.url
        if (url.scheme != "https" || url.host != HOST) return empty404()
        val path = (url.path ?: "").removePrefix("/")
        if (path == "__lecturas/paginator.js") {
            return runCatching {
                WebResourceResponse("text/javascript", "utf-8", context.assets.open("epub/paginator.js"))
            }.getOrElse { empty404() }
        }
        if (path.startsWith("__lecturas/fonts/")) {
            val name = path.removePrefix("__lecturas/fonts/")
            if (name.contains('/') || !name.endsWith(".ttf")) return empty404()
            return runCatching { WebResourceResponse("font/ttf", null, context.assets.open("fonts/$name")) }.getOrElse { empty404() }
        }
        val book = epub ?: return empty404()
        // The path decoded once (`Uri.path` is already decoded; decoding it again broke names with «%»).
        val decoded = android.net.Uri.decode((url.encodedPath ?: "").removePrefix("/"))
        // EpubBook locks itself, and never while it counts the book's letters (review round 2: the first page waited 6 s).
        val served = runCatching { book.serve(decoded) }.getOrNull() ?: return empty404()
        val (bytes, mime) = served
        val nonce = ByteArray(16).also { random.nextBytes(it) }.joinToString("") { "%02x".format(it) }
        val csp = "default-src 'none'; script-src 'nonce-$nonce'; style-src $ORIGIN 'unsafe-inline'; img-src $ORIGIN data:; " +
            "font-src $ORIGIN; media-src $ORIGIN; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
        val headers = mapOf("Content-Security-Policy" to csp, "Cache-Control" to "no-store")
        val body = if (mime == "application/xhtml+xml") inject(bytes, nonce) else bytes
        return WebResourceResponse(mime, if (mime.startsWith("text/") || mime.endsWith("xml")) "utf-8" else null, 200, "OK", headers, ByteArrayInputStream(body))
    }

    /**
     * The paginator script tag, with this document's nonce, at the start of `<head>` (or of the root element), and a
     * viewport of the view's width at scale 1 at its end (after the book's own, so it wins). Without it Chrome widens
     * the layout viewport to 4 screen widths (the columns overflow and the minimum scale is ¼), and the visual viewport
     * — what is drawn, and what the native scroll moves — drifted inside it, up to 3 pages away from the page the
     * paginator measured, hit-tested and highlighted (review round 3: highlights saved on text three screens earlier,
     * a «next» turn going back, the page cut sideways after a resize).
     */
    private fun inject(xhtml: ByteArray, nonce: String): ByteArray {
        val s = String(xhtml, Charsets.UTF_8)
        val tag = "<script nonce=\"$nonce\" src=\"$ORIGIN/__lecturas/paginator.js\"></script>"
        val head = Regex("<head(\\s[^>]*)?>").find(s)
        val out = if (head != null) {
            val withScript = s.substring(0, head.range.last + 1) + tag + s.substring(head.range.last + 1)
            val close = Regex("</head\\s*>").find(withScript, head.range.last + 1 + tag.length)
            if (close != null) withScript.substring(0, close.range.first) + VIEWPORT + withScript.substring(close.range.first)
            else withScript.substring(0, head.range.last + 1 + tag.length) + VIEWPORT + withScript.substring(head.range.last + 1 + tag.length)
        } else {
            val html = Regex("<html(\\s[^>]*)?>").find(s) ?: return xhtml
            s.substring(0, html.range.last + 1) + "<head>$tag$VIEWPORT</head>" + s.substring(html.range.last + 1)
        }
        return out.toByteArray(Charsets.UTF_8)
    }

    // MARK: Loading and pagination
    //
    // One position is the source of truth (review round 3): `anchor`, the first character of the screen page the reader
    // last went to (a turn, a jump, a seek, the reopening). Every re-layout — the chrome showing or hiding, a rotation, a
    // window resize, the «Aa» settings, images or fonts arriving late — puts the page that holds `anchor` on screen
    // again and never moves `anchor` itself, so the place cannot drift however often the layout changes. The page shown,
    // `pageInSpine`, the paginator's page and the native scroll are checked to agree after every placement.

    private fun load(index: Int, target: Locator.Epub?, last: Boolean = false) {
        val book = epub ?: run { main.postDelayed({ load(index, target, last) }, 100); return }
        if (index !in book.spine.indices) return
        spine = index
        ready = false
        pendingTarget = target
        pendingLast = last
        placementIsRelayout = false
        // A jump or a reopening to a known character keeps that character on screen through the item's late reflows.
        anchor = target?.takeIf { it.path.isNotEmpty() && it.spine == index }
        loadGen++
        web.loadUrl("$ORIGIN/" + android.net.Uri.encode(book.spine[index].path, "/"))
    }

    /** Two columns per screen page when the reader area is landscape and wide (D22: ≥ 860 dp and ≥ 1.2 × the height). */
    internal val twoColumns: Boolean get() {
        val w = width / density
        val h = height / density
        return w >= 860 && w >= 1.2f * h
    }

    private fun settingsJson(): String {
        val w = width / density
        val h = height / density
        val margin = if (w >= 600) 48 else 24
        return "{\"width\":$w,\"height\":$h,\"margin\":$margin,\"fontSize\":${EpubSettings.fontSize},\"typeface\":\"${EpubSettings.typeface}\"," +
            "\"theme\":\"${EpubSettings.effective}\",\"columns\":${if (twoColumns) 2 else 1},\"fixed\":false,\"fontBase\":\"$ORIGIN/__lecturas/fonts/\",\"lang\":\"${model.book.language.filter { it.isLetterOrDigit() || it == '-' }}\"}"
    }

    private fun currentKey() = "${width}x$height@$density|${EpubSettings.fontSize}|${EpubSettings.typeface}|${EpubSettings.effective}"

    private fun setup() {
        if (width <= 0 || height <= 0) return
        settingsKey = currentKey()
        setupGen++
        placing = true
        setBackgroundColor(EpubSettings.background)
        web.setBackgroundColor(EpubSettings.background)
        web.evaluateJavascript(
            "window.__lp=null;(function(){var o=document.getElementById('$SPACER');if(o)o.remove();})();" +
                "window.LecturasPaginator&&LecturasPaginator.setup(${settingsJson()}).then(function(r){window.__lp=r;});" + watcherJs(), null,
        )
        poll(0, setupGen)
    }

    /**
     * Late reflows (an image decoded after the paginator's 1.5 s wait, a font, the body resized) are reported by the page
     * itself: a debounced `console.log` with this view's token, caught by [Chrome]. The book's own scripts are stripped
     * and blocked by the CSP, so only this script can say it.
     */
    private fun watcherJs(): String =
        // Chrome's scroll anchoring would shift the columns by itself when content above the view reflows: off, the
        // anchor (not the browser) decides the page.
        "(function(){try{document.documentElement.style.overflowAnchor='none';if(document.body)document.body.style.overflowAnchor='none';}catch(e){}" +
            "if(window.__lw)return;var t=null,tok='$token';function fire(){if(t)clearTimeout(t);t=setTimeout(function(){t=null;console.log(tok+'reflow');},150);}" +
            "window.__lw={bw:0};document.addEventListener('load',function(e){var n=e.target&&e.target.localName;if(n==='img'||n==='image'||n==='video'||n==='link'||n==='object')fire();},true);" +
            "if(document.fonts&&document.fonts.addEventListener)document.fonts.addEventListener('loadingdone',fire);" +
            "if(window.ResizeObserver&&document.body){var first=true;new ResizeObserver(function(){if(first){first=false;return;}fire();}).observe(document.body);}" +
            "var k=0,iv=setInterval(function(){var b=document.body;if(!b)return;var w=b.scrollWidth;if(window.__lw.bw&&w!==window.__lw.bw)fire();window.__lw.bw=w;if(++k>60)clearInterval(iv);},500);})();"

    private val token = "lecturas-" + java.lang.Long.toHexString(random.nextLong()) + ":"

    private inner class Chrome : android.webkit.WebChromeClient() {
        override fun onConsoleMessage(m: android.webkit.ConsoleMessage): Boolean {
            if (m.message() == token + "reflow") main.post { reflowed() }
            return true
        }
    }

    private fun poll(n: Int, gen: Int) {
        web.evaluateJavascript("JSON.stringify(window.__lp||null)") { r ->
            if (gen != setupGen) return@evaluateJavascript
            val v = runCatching { JsonValue.parse(unquote(r)) }.getOrNull()
            val pages = v?.objectValue?.get("pages")?.intValue
            if (pages == null) {
                if (n < 100) main.postDelayed({ poll(n + 1, gen) }, 40)
                return@evaluateJavascript
            }
            // The paginator counts pages from the scroll width; content it misses (a page ending with a table, review
            // round 2) is counted from where the text's own boxes are, and the scroll width is padded to reach it.
            measurePages(pages) { real ->
                if (gen != setupGen) return@measurePages
                pagesInSpine = real
                ready = true
                padScrollWidth(real)
                placeAfterLoad()
            }
        }
    }

    /** The screen pages the item really has: the paginator's count, or more when text lies in later columns. */
    private fun measurePages(counted: Int, cb: (Int) -> Unit) {
        val w = width / density
        js("(function(){var w=$w,sx=window.scrollX||0,m=0,b=document.body;if(!b)return 0;" +
            "var t=document.createTreeWalker(b,NodeFilter.SHOW_TEXT,null,false),n,r=document.createRange(),k=0;" +
            "while((n=t.nextNode())&&k<20000){k++;if(!n.data.trim())continue;r.selectNodeContents(n);var q=r.getClientRects();" +
            "for(var i=0;i<q.length;i++){if(q[i].width>0||q[i].height>0)m=Math.max(m,Math.floor((q[i].left+sx+1)/w));}}" +
            "var e=b.getElementsByTagName('img');for(var j=0;j<e.length&&j<2000;j++){var g=e[j].getBoundingClientRect();if(g.width>0)m=Math.max(m,Math.floor((g.left+sx+1)/w));}" +
            "return m+1;})()") { r ->
            cb(maxOf(counted, r.toIntOrNull() ?: counted, 1))
        }
    }

    /** Why a page is placed: the reader turned (the anchor becomes the page's first character), went to a character (it stays the anchor), or the layout changed (the anchor stays). */
    private enum class Placement { MOVE, TARGET, RELAYOUT }

    private fun placeAfterLoad() {
        val t = pendingTarget
        pendingTarget = null
        val relayout = placementIsRelayout
        placementIsRelayout = false
        val report = if (relayout) Placement.RELAYOUT else Placement.MOVE
        when {
            t != null && t.path.isNotEmpty() -> placeAt(t, if (relayout) Placement.RELAYOUT else Placement.TARGET)
            t != null -> {
                // A position without a path (seek): the matching fraction of the item.
                val doc = epub?.document(spine)
                val off = (t.offset).coerceAtLeast(0)
                val frac = if (doc != null && doc.textMap.length > 0) off.toDouble() / doc.textMap.length else 0.0
                goToPage((frac * pagesInSpine).toInt(), report = report)
            }
            pendingLast -> goToPage(pagesInSpine - 1, report = report)
            else -> goToPage(pageInSpine.coerceAtMost(pagesInSpine - 1), report = report)
        }
    }

    /** The screen page holding the character `t` (same item), placed. */
    private fun placeAt(t: Locator.Epub, report: Placement) {
        val gen = loadGen
        js("LecturasPaginator.pageOf(${pathJs(t.path)},${t.offset})") { p ->
            if (gen != loadGen) return@js
            goToPage(p.toIntOrNull() ?: pageInSpine, report = report)
        }
    }

    private fun unquote(r: String?): String {
        if (r == null || r == "null") return "null"
        return runCatching { JsonValue.parse(r).stringValue }.getOrNull() ?: r
    }

    private fun js(expr: String, cb: (String) -> Unit) {
        web.evaluateJavascript("JSON.stringify($expr)") { r -> cb(unquote(r)) }
    }

    private fun pathJs(p: List<Int>) = p.joinToString(",", "[", "]")

    /**
     * Chrome leaves the body's right padding out of the scroll width (it ends at `pages × width − margin`), so scrolling
     * to the last screen page — or to a page counted from a seek — was clamped short by the margin and the page showed
     * shifted sideways (F20). A 1 px spacer outside the body (never part of the text map) at the last page's right edge
     * makes every page a whole column away.
     */
    private fun padScrollWidth(pages: Int) {
        val w = width / density
        web.evaluateJavascript(
            "(function(){var d=document.getElementById('$SPACER');if(!d){d=document.createElementNS('http://www.w3.org/1999/xhtml','div');" +
                "d.id='$SPACER';d.setAttribute('aria-hidden','true');document.documentElement.appendChild(d);}" +
                "d.style.cssText='position:absolute;top:0;left:'+(${pages}*$w-1)+'px;width:1px;height:1px;margin:0;padding:0;border:0;';})()", null,
        )
    }

    /**
     * Puts screen page `p` on screen at a whole column. The answer says where the window really is: a column the scroll
     * could not reach is re-measured and padded once (review round 2). The shown page's position is reported to the
     * model; `report` says what happens to the anchor ([Placement]).
     */
    private fun goToPage(p: Int, retry: Boolean = true, report: Placement = Placement.MOVE) {
        val w = width / density
        val gen = loadGen
        js("(function(){var c=LecturasPaginator.goTo($p);var x=c*$w;var se=document.scrollingElement||document.documentElement;" +
            "if(Math.abs(se.scrollLeft-x)>0.5){se.scrollLeft=x;window.scrollTo(x,0);}if(window.scrollY)window.scrollTo(window.scrollX,0);return [c,window.scrollX,x];})()") { r ->
            if (gen != loadGen) return@js
            val a = runCatching { JsonValue.parse(r).arrayValue }.getOrNull()
            val c = a?.getOrNull(0)?.intValue ?: 0
            val sx = a?.getOrNull(1)?.doubleValue ?: 0.0
            val want = a?.getOrNull(2)?.doubleValue ?: 0.0
            if (retry && abs(sx - want) > 1.0) {
                padScrollWidth(maxOf(pagesInSpine, c + 1))
                goToPage(p, retry = false, report = report)
                return@js
            }
            pageInSpine = c
            offset = 0f
            placing = false
            web.scrollTo(Math.round(c * width.toFloat()), 0)
            if (crossDir == 0) web.translationX = 0f
            overlay.translationX = web.translationX
            revealed()
            reportPosition(report)
            refreshGeometry()
            // The size or the settings changed while this placement was on its way: lay out again for the new ones.
            if (ready && currentKey() != settingsKey) scheduleRelayout()
            else if (reflowPending && settle == null && !swipingNow) { reflowPending = false; reflowed() }
        }
    }

    /** Bumped by every load: answers about an older document are dropped. */
    private var loadGen = 0
    /** Bumped by every setup (a load or a re-layout): polls of an older one stop. */
    private var setupGen = 0
    /** Bumped by every re-layout and late reflow: a gesture that began before one is not trusted (hit-tests moved). */
    private var layoutGen = 0
    /** The first character of the page the reader last went to (see the MARK comment above); null before any. */
    private var anchor: Locator.Epub? = null
    /** The setup under way is a re-layout (size, settings): its placement does not move [anchor]. */
    private var placementIsRelayout = false
    /** A late reflow arrived during a gesture or a settle: handled when the page rests. */
    private var reflowPending = false

    /** Tests: evaluates `expr` in the page (the result as JSON text). */
    internal fun evalForTests(expr: String, cb: (String) -> Unit) = js(expr, cb)

    /** Tests: the window's horizontal scroll, the paginator's page stride and its current page (F20; nothing moved). */
    internal fun scrollState(cb: (Double, Double, Int) -> Unit) {
        js("[window.scrollX,${width / density},LecturasPaginator.page()]") { r ->
            val a = runCatching { JsonValue.parse(r).arrayValue }.getOrNull()
            cb(a?.getOrNull(0)?.doubleValue ?: -1.0, a?.getOrNull(1)?.doubleValue ?: 0.0, a?.getOrNull(2)?.intValue ?: -1)
        }
    }

    private var placing = false
    private var relayoutScheduled = false

    /** Tests: laid out for the current size and settings, the page placed, nothing pending. */
    internal val settledForTests: Boolean get() = ready && !placing && !relayoutScheduled && currentKey() == settingsKey && settle == null && offset == 0f

    /** Tests: the anchor, the native scroll (px) and the view width (px). */
    internal val anchorForTests: Locator.Epub? get() = anchor
    internal val nativeScrollForTests: Pair<Int, Int> get() = web.scrollX to width

    private var reportGen = 0

    /**
     * Reports the shown page's first character to the model (label, progress). After a turn it becomes the anchor; after
     * a jump the anchor stays the character jumped to; after a re-layout the anchor stays and the model only learns the
     * page's new start (not a turn: no «Volver» count, no «Terminado»).
     */
    private fun reportPosition(why: Placement) {
        val gen = ++reportGen
        js("LecturasPaginator.firstVisible()") { r ->
            val o = runCatching { JsonValue.parse(r).objectValue }.getOrNull()
            val book = epub ?: return@js
            val idx = spine
            val path = o?.get("path")?.arrayValue?.mapNotNull { it.intValue } ?: emptyList()
            val off = o?.get("offset")?.intValue ?: 0
            if (why == Placement.MOVE || anchor?.spine != idx) anchor = Locator.Epub(idx, path, off, 0.0)
            val moved = why != Placement.RELAYOUT
            // The locator's progression needs the whole book's letter counts (seconds on a first open of a large
            // EPUB): computed off the main thread; only the latest answer counts.
            model.scope.launch {
                val loc = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
                    runCatching {
                        val body = book.document(idx).textMap.offset(EpubPoint(path, off)) ?: 0
                        book.locator(idx, body) as Locator.Epub
                    }.getOrNull()
                } ?: return@launch
                if (gen != reportGen) return@launch
                model.epubMoved(loc, relayout = !moved)
                if (moved) announceForAccessibility(model.positionLabel)
            }
        }
    }

    fun sync() {
        model.jump?.let { j ->
            model.jump = null
            if (j is Locator.Epub) {
                if (j.spine != spine || !ready || j.path.isEmpty()) load(j.spine, j)
                else { anchor = j; placeAt(j, Placement.TARGET) }
            }
        }
        if (spine < 0 && width > 0) {
            load(model.epubLocator?.spine ?: 0, model.epubLocator)
        }
        if (ready && currentKey() != settingsKey && width > 0) scheduleRelayout()
        if (ready) refreshGeometry()
        overlay.guardEdges()
    }

    /** Tests: the band kept off the system Back gesture (overlay pixels), null when none. */
    internal val edgeBandForTests: Pair<Int, Int>? get() = overlay.edges.band

    private val relayoutRunnable = Runnable { relayout() }

    /**
     * The size or the settings changed: lay the item out again once they have settled (a chrome animation, a resize
     * or a fold sends several sizes), then show the page holding [anchor].
     */
    private fun scheduleRelayout() {
        relayoutScheduled = true
        main.removeCallbacks(relayoutRunnable)
        main.postDelayed(relayoutRunnable, RELAYOUT_DELAY_MS)
    }

    private fun relayout() {
        relayoutScheduled = false
        if (width <= 0 || height <= 0) return
        if (spine < 0) { sync(); return }
        // A load under way lays out with the size of its own setup; its placement checks the size and comes back here.
        if (!ready) return
        if (settle != null || swipingNow || crossDir != 0 || crossPending != 0) { scheduleRelayout(); return }
        if (currentKey() == settingsKey) return
        layoutGen++
        selection = null
        pendingTarget = anchor?.takeIf { it.spine == spine }
        pendingLast = false
        placementIsRelayout = true
        setup()
    }

    /** The page reflowed by itself (late images or fonts): count the pages again and show the page holding [anchor]. */
    private fun reflowed() {
        if (!ready || crossDir != 0 || crossPending != 0) return
        if (settle != null || swipingNow) { reflowPending = true; return }
        layoutGen++
        placing = true
        val gen = loadGen
        js("LecturasPaginator.pages()") { counted ->
            if (gen != loadGen) return@js
            measurePages(counted.toIntOrNull() ?: pagesInSpine) { real ->
                if (gen != loadGen) return@measurePages
                pagesInSpine = real
                padScrollWidth(real)
                val a = anchor?.takeIf { it.spine == spine && it.path.isNotEmpty() }
                if (a != null) placeAt(a, Placement.RELAYOUT) else goToPage(pageInSpine.coerceAtMost(real - 1), report = Placement.RELAYOUT)
            }
        }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (spine < 0) post { sync() } else scheduleRelayout()
    }

    /** The shown page and the paginator disagreed: put the page holding [anchor] back on screen, everything agreeing. */
    private fun resyncShown() {
        if (!ready || settle != null || crossDir != 0) return
        reflowed()
    }

    // MARK: Turning pages (docs/SPEC.md «Reader»; «como en Apple Libros», review round 2)
    //
    // The page follows the finger: inside a spine item the web view's own columns scroll with it (the neighbouring
    // screen page slides in beside the current one); across items a screen copy of the old page slides away while the
    // next item, loaded as soon as the drag heads there, slides in beside it. Releasing settles with a spring seeded by
    // the finger's velocity (PageTurn: ≥ 40 dp or a flick > 300 dp/s turns). Taps on the edges, keys and the a11y
    // actions run the same spring.

    /** How far the current page is shown from its place (px, positive = moved right, towards the previous page). */
    private var offset = 0f
    private var settle: SpringDriver? = null
    private var settleDir = 0
    private val velocity = FlingVelocity()
    /** ±1 while the old page (`snapshot`) slides beside the neighbouring spine item; 0 otherwise. */
    private var crossDir = 0
    /** A screen copy was asked for (a drag reached the item's edge, or a tap / key turn leaves the item). */
    private var crossPending = 0
    /** A release that came before the copy: settled when it arrives. */
    private var crossRelease: Pair<Int, Float>? = null
    /** Where a cancelled cross turn goes back to. */
    private var crossBack: Locator.Epub? = null
    /** The web view shows a document that is still being laid out (kept invisible meanwhile). */
    private var hiddenUntilReady = false

    private fun neighbour(dir: Int): Boolean {
        val book = epub ?: return false
        return if (dir > 0) spine + 1 < book.spine.size else spine > 0
    }

    private fun canTurn(dir: Int): Boolean = if (dir > 0) pageInSpine + 1 < pagesInSpine || neighbour(1) else pageInSpine > 0 || neighbour(-1)

    /** Shows the page `o` px from its place: the columns scroll inside the item; past its ends, a cross turn or the rubber band. */
    private fun applyOffset(o: Float) {
        offset = o
        if (crossDir != 0) {
            snapshot.translationX = o
            web.translationX = o + crossDir * width
            overlay.translationX = web.translationX
            return
        }
        val base = pageInSpine * width.toFloat()
        val maxScroll = (pagesInSpine - 1).coerceAtLeast(0) * width.toFloat()
        val want = base - o
        val clamped = want.coerceIn(0f, maxScroll)
        val excess = want - clamped
        web.scrollTo(Math.round(clamped), 0)
        val dir = if (excess > 0) 1 else if (excess < 0) -1 else 0
        if (dir != 0 && neighbour(dir) && crossPending == 0 && ready && swipingNow) beginCross(dir)
        // Past the item's end with a neighbour: the page leaves 1:1 (once its screen copy is taken: held still for the
        // frame or two that takes, so the copy is of the page at its place); past the book's end: the rubber band.
        val t = when {
            dir == 0 -> 0f
            neighbour(dir) -> if (crossPending != 0) 0f else -excess
            else -> -PageTurn.rubber(excess, width.toFloat())
        }
        web.translationX = t
        overlay.translationX = (base - clamped) + t
    }

    private var swipingNow = false

    /** A turn into the neighbouring spine item: copy the screen, then load the neighbour beside it. */
    private fun beginCross(dir: Int) {
        crossPending = dir
        val book = epub ?: return
        val here = anchor ?: model.epubLocator
        model.scope.launch {
            val bmp = PageBand.capture(this@EpubReaderView) ?: runCatching {
                android.graphics.Bitmap.createBitmap(width, height, android.graphics.Bitmap.Config.ARGB_8888).also { draw(Canvas(it)) }
            }.getOrNull()
            if (crossPending != dir || bmp == null) { crossPending = 0; return@launch }
            // The copy is of the page as it was at its place: shown where the page is now.
            snapshot.setImageBitmap(bmp)
            snapshot.translationX = 0f
            snapshot.visibility = View.VISIBLE
            crossBack = here
            crossDir = dir
            web.scrollTo(0, 0)
            web.alpha = 0f
            hiddenUntilReady = true
            shapes = emptyList(); stickyIcons = emptyList(); overlay.invalidate()
            val from = offset
            if (dir > 0) { pageInSpine = 0; load(spine + 1, null) } else load(spine - 1, null, last = true)
            applyOffset(from)
            crossRelease?.let { (d, v) -> crossRelease = null; settleTo(d, v) }
        }
        if (book.spine.isEmpty()) crossPending = 0
    }

    /** The web view's document is laid out at its page: show it, and end a cross turn waiting for it. */
    private fun revealed() {
        if (!hiddenUntilReady) return
        hiddenUntilReady = false
        web.alpha = 1f
        if (crossDir != 0 && settle == null && crossBack == null) endCross()
    }

    private fun endCross() {
        crossDir = 0
        crossPending = 0
        snapshot.visibility = View.GONE
        snapshot.setImageDrawable(null)
        snapshot.translationX = 0f
        web.translationX = 0f
        overlay.translationX = 0f
        offset = 0f
    }

    /** Settles to page `dir` (−1, 0, +1 from the current one) with a spring starting at `v` px/s. */
    private fun settleTo(dir0: Int, v: Float) {
        if (crossPending != 0 && crossDir == 0) {
            // The screen copy is on its way: settle when it arrives (a turn back needs no copy).
            if (dir0 == crossPending) { crossRelease = dir0 to v; return }
            crossPending = 0
        }
        val dir = if (crossDir != 0) (if (dir0 == crossDir) dir0 else 0) else if (dir0 != 0 && !canTurn(dir0)) 0 else dir0
        settle?.cancel()
        settleDir = dir
        val target = -dir * width.toFloat()
        val d = SpringDriver(offset, v, target, if (dir == 0) PageTurn.BACK else PageTurn.TURN, { applyOffset(it) }) {
            settle = null
            settled(dir)
        }
        settle = d
        d.start()
    }

    private fun settled(dir: Int) {
        settleDir = 0
        if (crossDir != 0) {
            if (dir != 0) {
                // The neighbour is now the page; it shows once it is laid out.
                crossBack = null
                snapshot.visibility = View.GONE
                snapshot.setImageDrawable(null)
                web.translationX = 0f
                overlay.translationX = 0f
                offset = 0f
                if (!hiddenUntilReady) endCross()
            } else {
                // Back to the old page: its copy stays on screen while its item loads again.
                val back = crossBack
                crossBack = null
                snapshot.translationX = 0f
                web.translationX = 0f
                web.alpha = 0f
                hiddenUntilReady = true
                if (back != null) load(back.spine, back) else endCross()
            }
            return
        }
        if (dir != 0) pageInSpine = (pageInSpine + dir).coerceIn(0, pagesInSpine - 1)
        offset = 0f
        goToPage(pageInSpine)
    }

    /** Stops a settling page where it is (a finger caught it); a turn under way inside the item counts as done. */
    private fun catchSettle(): Boolean {
        val s = settle ?: return true
        if (crossDir != 0) { s.finish(); return false }
        s.cancel()
        settle = null
        val d = settleDir
        settleDir = 0
        if (d != 0) {
            pageInSpine = (pageInSpine + d).coerceIn(0, pagesInSpine - 1)
            offset += d * width
        }
        return true
    }

    fun turn(dir: Int) {
        if (!ready && crossDir == 0) return
        if (settle != null && !catchSettle()) return
        if (!canTurn(dir)) { if (offset != 0f) settleTo(0, 0f); return }
        val n = pageInSpine + dir
        if (n in 0 until pagesInSpine || crossDir != 0) { settleTo(dir, 0f); return }
        // Into the neighbouring item: copy the screen, load it beside, slide.
        crossRelease = dir to 0f
        if (crossPending == 0) beginCross(dir)
    }

    /** Tests: the page's offset from its place (px), the web view's scroll and translation. */
    internal val slideForTests: Triple<Float, Int, Float> get() = Triple(offset, web.scrollX, web.translationX)
    internal val pageInSpineForTests: Int get() = pageInSpine
    internal val pagesInSpineForTests: Int get() = pagesInSpine
    internal val spineForTests: Int get() = spine
    /** Tests: [Kotlin page, native scroll / width, JS scrollX / stride, JS page, first visible text]. */
    internal fun stateForTests(cb: (String) -> Unit) {
        val nat = "[${web.scrollX},$width,$density,${web.translationX},${overlay.translationX}]"
        js("(function(){var f=LecturasPaginator.firstVisible();var t='';if(f){var e=document.body;for(var i=0;i<f.path.length;i++)e=e.children[f.path[i]];t=(e.textContent||'').substr(f.offset,60);}" +
            "return [$pageInSpine,$nat,window.scrollX/${width / density},LecturasPaginator.page(),LecturasPaginator.pages(),$pagesInSpine,t,window.scrollY,document.documentElement.scrollWidth,window.innerWidth,window.devicePixelRatio,(window.visualViewport?[visualViewport.scale,visualViewport.offsetLeft,visualViewport.pageLeft]:null)];})()") { cb(it) }
    }
    internal val readyForTests: Boolean get() = ready

    // MARK: Overlay geometry (CSS px → view px)

    private class Shape(val rects: List<RectF>, val color: Int, val id: String?, val kind: Int)

    private var shapes: List<Shape> = emptyList()

    /** Tests: the drawn highlights (id → rects in view pixels). */
    internal val highlightRectsForTests: Map<String, List<RectF>> get() = shapes.filter { it.kind == 0 && it.id != null }.associate { it.id!! to it.rects }
    private var stickyIcons: List<Pair<String, RectF>> = emptyList()

    private fun rectsOf(json: String): List<RectF> = runCatching {
        JsonValue.parse(json).arrayValue?.mapNotNull { q ->
            val a = q.arrayValue?.mapNotNull { it.doubleValue } ?: return@mapNotNull null
            if (a.size < 4) null else RectF((a[0] * density).toFloat(), (a[1] * density).toFloat(), ((a[0] + a[2]) * density).toFloat(), ((a[1] + a[3]) * density).toFloat())
        }
    }.getOrNull() ?: emptyList()

    private var geometryGen = 0

    /** Asks the paginator for the rects of this screen page's highlights, hits and sticky notes. */
    private fun refreshGeometry() {
        val gen = ++geometryGen
        val out = ArrayList<Shape>()
        val icons = ArrayList<Pair<String, RectF>>()
        val hl = model.highlights.mapNotNull { h -> (h.anchor as? HighlightAnchor.Epub)?.takeIf { it.spine == spine }?.let { h to it } }
        val hits = model.hits.withIndex().filter { it.value.unit == spine && it.value.start != null && it.value.end != null }
        val sticks = model.stickies.filter { it.anchor.objectValue?.get("spine")?.intValue == spine }
        var pending = hl.size + hits.size + sticks.size
        fun done() {
            if (--pending <= 0 && gen == geometryGen) { shapes = out.toList(); stickyIcons = icons.toList(); overlay.invalidate() }
        }
        if (pending == 0) { shapes = emptyList(); stickyIcons = emptyList(); overlay.invalidate(); return }
        for ((h, a) in hl) js("LecturasPaginator.rects(${pathJs(a.start.path)},${a.start.offset},${pathJs(a.end.path)},${a.end.offset})") { r ->
            out += Shape(rectsOf(r), hexArgb(h.color.highlightHex, 115), h.id, 0); done()
        }
        for ((i, h) in hits) js("LecturasPaginator.rects(${pathJs(h.start!!.path)},${h.start!!.offset},${pathJs(h.end!!.path)},${h.end!!.offset})") { r ->
            out += Shape(rectsOf(r), if (i == model.hitIndex) 0x66FF9500 else 0x40FFB020, null, 1); done()
        }
        for (s in sticks) {
            val o = s.anchor.objectValue!!
            val path = o["path"]?.arrayValue?.mapNotNull { it.intValue } ?: emptyList()
            js("LecturasPaginator.caretRect(${pathJs(path)},${o["offset"]?.intValue ?: 0})") { r ->
                rectsOf("[$r]").firstOrNull()?.let { c ->
                    val sz = 22 * density
                    icons += s.id to RectF(c.left - sz / 2, c.top - sz, c.left + sz / 2, c.top)
                }
                done()
            }
        }
    }

    // MARK: Input (the overlay takes every touch)

    private var selection: Pair<EpubPoint, List<RectF>>? = null

    private inner class Overlay : View(context) {
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1.5f * density; color = 0xFFFF9500.toInt() }
        private var downX = 0f
        private var downY = 0f
        private var penGesture = false
        private var ignored = false
        private var hover: android.graphics.PointF? = null
        private val button = PenButton { model.switchToPrevious() }
        private val palm = PalmPolicy(resources.displayMetrics.xdpi / 25.4f)
        private val hoverPaint = Paint(Paint.ANTI_ALIAS_FLAG)

        init {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        override fun onDraw(canvas: Canvas) {
            val dark = EpubSettings.effective == "dark"
            for (s in shapes) {
                fill.color = if (s.kind == 0 && dark) (s.color and 0x00FFFFFF) or (0x59 shl 24) else s.color
                fill.blendMode = if (s.kind == 0 && !dark) BlendMode.MULTIPLY else null
                for (r in s.rects) {
                    canvas.drawRect(r, fill)
                    if (s.kind == 1) canvas.drawRect(r, stroke)
                }
            }
            fill.blendMode = null
            for ((id, r) in stickyIcons) {
                val n = model.stickies.firstOrNull { it.id == id } ?: continue
                Exports.drawStickyIcon(canvas, r.centerX(), r.centerY(), r.width(), n.color)
            }
            hover?.let { h ->
                hoverPaint.color = if (model.tool == ReaderTool.MANO) 0x66000000 else hexArgb(model.color.highlightHex, 0xCC)
                canvas.drawCircle(h.x, h.y, 4 * density, hoverPaint)
            }
            selection?.second?.let { rs ->
                fill.color = hexArgb(model.color.highlightHex, 140)
                fill.blendMode = if (dark) null else BlendMode.MULTIPLY
                for (r in rs) canvas.drawRect(r, fill)
                fill.blendMode = null
            }
        }

        private val detector = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(e: MotionEvent) = true
            override fun onSingleTapUp(e: MotionEvent): Boolean { if (!caught && !decided) tap(e.x, e.y); return true }
        })
        private val slop = android.view.ViewConfiguration.get(context).scaledTouchSlop.toFloat()
        /** The gesture's direction is known (past the slop): horizontal = a swipe, else nothing. */
        private var decided = false
        /** The finger landed on a settling page (it stopped there; no tap). */
        private var caught = false
        /** A cross turn finishing: this gesture does nothing. */
        private var busy = false
        private var startX = 0f
        private var dragBase = 0f

        /** Finger (or the pen under Mano): the page follows a horizontal drag and settles on release (PageTurn). */
        private fun navigate(e: MotionEvent) {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    velocity.reset()
                    decided = false
                    swipingNow = false
                    busy = false
                    caught = settle != null
                    if (settle != null && !catchSettle()) busy = true
                    dragBase = offset
                }
                MotionEvent.ACTION_MOVE -> if (!busy) {
                    val dx = e.x - downX
                    val dy = e.y - downY
                    if (!decided && kotlin.math.hypot(dx, dy) > slop) {
                        decided = true
                        swipingNow = abs(dx) > abs(dy) && (ready || crossDir != 0)
                        if (swipingNow) { parent?.requestDisallowInterceptTouchEvent(true); startX = e.x }
                    }
                    if (swipingNow) applyOffset((dragBase + e.x - startX).coerceIn(-width.toFloat(), width.toFloat()))
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    val wasSwiping = swipingNow
                    swipingNow = false
                    if (busy) { busy = false; return }
                    if (wasSwiping) {
                        // ≥ 40 dp, or a flick > 300 dp/s in the drag's direction, turns; the spring starts at the finger's speed.
                        val vx = if (e.actionMasked == MotionEvent.ACTION_UP) velocity.velocity(e.eventTime).coerceIn(-12_000 * density, 12_000 * density) else 0f
                        settleTo(PageTurn.direction(offset, vx, density, canTurn(-1), canTurn(1)), vx)
                    } else if (offset != 0f && settle == null) settleTo(0, 0f)
                }
            }
            if (e.actionMasked == MotionEvent.ACTION_DOWN || e.actionMasked == MotionEvent.ACTION_MOVE) velocity.add(e)
        }

        /** The system Back gesture stays off tool strokes starting at the screen's edge (review round 3). */
        val edges = EdgeGuard(this)
        private var penInRange = false

        fun guardEdges(at: Float? = null) = edges.update(model.tool != ReaderTool.MANO || penInRange, at)

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            guardEdges()
        }

        /**
         * Pen hover (a dot where the tip would land) and the side button (press and release without touching → previous
         * tool). A mouse is not a pen in range: its hover never makes fingers be ignored (review round 3); its wheel turns.
         */
        override fun onGenericMotionEvent(e: MotionEvent): Boolean {
            if (e.actionMasked == MotionEvent.ACTION_SCROLL) {
                val v = e.getAxisValue(MotionEvent.AXIS_VSCROLL).takeIf { it != 0f } ?: -e.getAxisValue(MotionEvent.AXIS_HSCROLL)
                if (v < 0) turn(1) else if (v > 0) turn(-1)
                return true
            }
            if (!PalmPolicy.hoverIsPen(e.getToolType(0))) return super.onGenericMotionEvent(e)
            button.generic(e.actionMasked, e.actionButton, e.buttonState)
            when (e.actionMasked) {
                MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> {
                    hover = android.graphics.PointF(e.x, e.y); palm.penHovering = true; penInRange = true; guardEdges(e.y); invalidate()
                }
                MotionEvent.ACTION_HOVER_EXIT -> { hover = null; palm.penHovering = false; penInRange = false; guardEdges(); invalidate() }
            }
            return true
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(e: MotionEvent): Boolean {
            val pen = PalmPolicy.isPen(e.getToolType(0))
            if (pen) {
                button.touch(e.actionMasked, e.buttonState)
                if (e.actionMasked == MotionEvent.ACTION_DOWN || e.actionMasked == MotionEvent.ACTION_MOVE) guardEdges(e.y)
                if (e.actionMasked == MotionEvent.ACTION_DOWN) { palm.penDown(); hover = null }
                if (e.actionMasked == MotionEvent.ACTION_UP || e.actionMasked == MotionEvent.ACTION_CANCEL) palm.penUp(e.eventTime)
            }
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                downX = e.x; downY = e.y
                val (t, major, canceled) = PalmPolicy.of(e, 0)
                // A palm, or a finger while the pen is down or in range (and just after), is ignored (D28).
                ignored = !pen && palm.ignoreFinger(e.eventTime, t, major, canceled)
                // D29 «Anotar con el dedo»: one finger uses the tool too (Mano still navigates).
                penGesture = (pen || (!ignored && ReadingSettings.fingerAnnotates)) && model.tool != ReaderTool.MANO && stickyAt(e.x, e.y) == null
            }
            if (ignored) return true
            if (!pen && e.actionMasked == MotionEvent.ACTION_POINTER_DOWN) {
                // A second contact that is a pen takes over; a palm landing cancels nothing it did not start.
                val i = e.actionIndex
                if (PalmPolicy.isPen(e.getToolType(i))) { ignored = true; return true }
                // A second finger ends a one-finger tool gesture (D29): two fingers navigate.
                if (penGesture) { penGesture = false; selection = null; invalidate() }
            }
            if (!penGesture) {
                navigate(e)
                detector.onTouchEvent(e)
                return true
            }
            when (model.tool) {
                ReaderTool.RESALTAR -> select(e)
                ReaderTool.NOTA -> if (e.actionMasked == MotionEvent.ACTION_UP && abs(e.x - downX) < 12 * density) placeSticky(e.x, e.y)
                ReaderTool.MARCADOR -> if (e.actionMasked == MotionEvent.ACTION_UP) model.message = "El marcador libre en EPUB todavía no está disponible en Android"
                else -> {}
            }
            return true
        }

        /** [layoutGen] when the selection began: a re-layout or reflow during it makes its hit-tests untrustworthy. */
        private var selectGen = -1

        /**
         * Hit-tests (x, y) (CSS px) and says whether the page the paginator measures is the page on screen: its page,
         * the window's column and the native scroll all equal `pageInSpine`, at rest, with no re-layout since the
         * selection began. A highlight is only ever made from an answer that agrees (review round 3).
         */
        private fun hitShown(x: Float, y: Float, cb: (String?, Boolean) -> Unit) {
            val w = width / density
            val gen = loadGen
            js("[LecturasPaginator.hit($x,$y),LecturasPaginator.page(),Math.round(window.scrollX/$w)]") { r ->
                if (gen != loadGen) return@js
                val a = runCatching { JsonValue.parse(r).arrayValue }.getOrNull()
                val hit = a?.getOrNull(0)?.let { if (it.objectValue != null) it.toString() else null }
                val agrees = a?.getOrNull(1)?.intValue == pageInSpine && a.getOrNull(2)?.intValue == pageInSpine &&
                    Math.round(web.scrollX / width.coerceAtLeast(1).toFloat()) == pageInSpine && offset == 0f && settle == null &&
                    selectGen == layoutGen
                cb(hit, agrees)
            }
        }

        private fun select(e: MotionEvent) {
            val x = e.x / density
            val y = e.y / density
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    selectGen = layoutGen
                    selection = null
                    hitShown(x, y) { r, ok -> if (ok) r?.let { pointOf(it) }?.let { selection = it to emptyList() } }
                }
                MotionEvent.ACTION_MOVE -> {
                    val from = selection?.first ?: return
                    hitShown(x, y) { r, ok ->
                        if (!ok) { selection = null; invalidate(); return@hitShown }
                        val to = r?.let { pointOf(it) } ?: return@hitShown
                        val doc = epub?.document(spine) ?: return@hitShown
                        val sel = TextSelection.epubRange(doc, from, to) ?: return@hitShown
                        js("LecturasPaginator.rects(${pathJs(sel.start.path)},${sel.start.offset},${pathJs(sel.end.path)},${sel.end.offset})") { rr ->
                            if (selection?.first == from) { selection = from to rectsOf(rr); invalidate() }
                        }
                    }
                }
                MotionEvent.ACTION_UP -> {
                    val from = selection?.first
                    hitShown(x, y) { r, ok ->
                        selection = null
                        invalidate()
                        if (from == null && !ok) { resyncShown(); return@hitShown }
                        val to = r?.let { pointOf(it) } ?: return@hitShown
                        if (from == null) return@hitShown
                        if (!ok) {
                            // The page moved under the pen (a late image, a re-layout): nothing is saved on other text.
                            model.message = "La página se reacomodó mientras marcabas: volvé a marcar el texto"
                            resyncShown()
                            return@hitShown
                        }
                        val doc = epub?.document(spine) ?: return@hitShown
                        val sel = TextSelection.epubRange(doc, from, to)
                        if (sel == null) { tap(e.x, e.y); return@hitShown }
                        val anchor = HighlightAnchors.epub(spine, doc, sel.range.first, sel.range.last + 1) as? HighlightAnchor.Epub ?: return@hitShown
                        model.highlightEpub(anchor, model.epubLocator?.progression ?: 0.0)
                    }
                }
                MotionEvent.ACTION_CANCEL -> { selection = null; invalidate() }
            }
        }

        private fun pointOf(r: String): EpubPoint? = runCatching {
            val o = JsonValue.parse(r).objectValue ?: return null
            EpubPoint(o["path"]?.arrayValue?.mapNotNull { it.intValue } ?: return null, o["offset"]?.intValue ?: 0)
        }.getOrNull()

        private fun placeSticky(vx: Float, vy: Float) {
            js("LecturasPaginator.hit(${vx / density},${vy / density})") { r ->
                val p = pointOf(r) ?: return@js
                val book = epub ?: return@js
                val body = book.document(spine).textMap.offset(p) ?: return@js
                val loc = runCatching { book.locator(spine, body) }.getOrNull() ?: return@js
                model.addStickyAt(loc)
            }
        }

        private fun stickyAt(x: Float, y: Float): String? = stickyIcons.lastOrNull { it.second.contains(x, y) }?.first

        private fun tap(x: Float, y: Float) {
            stickyAt(x, y)?.let { onStickyTap(it); return }
            shapes.firstOrNull { s -> s.kind == 0 && s.rects.any { it.contains(x, y) } }?.id?.let { onHighlightTap(it); return }
            // A link under the tap: internal → jump (with «Volver a…»), external → «Copiar enlace», never opened.
            js("LecturasPaginator.hit(${x / density},${y / density})") { r ->
                val link = runCatching { JsonValue.parse(r).objectValue?.get("link")?.stringValue }.getOrNull()
                if (link.isNullOrBlank() || !followLink(link)) when {
                    x < width * 0.18f -> turn(-1)
                    x > width * 0.82f -> turn(1)
                    else -> onToggleChrome()
                }
            }
        }

        private fun followLink(href: String): Boolean {
            val book = epub ?: return false
            val base = book.spine.getOrNull(spine)?.path ?: return false
            val target = runCatching { book.resolve(href, base) }.getOrNull()
            if (target != null) { model.jumpTo(target); return true }
            val scheme = href.substringBefore(':', "").lowercase()
            if (scheme == "http" || scheme == "https" || scheme == "mailto") { model.onExternalLink(href); return true }
            model.message = "Este enlace no lleva a ninguna parte del libro"
            return true
        }
    }

    companion object {
        const val HOST = "lecturas-epub.invalid"
        const val ORIGIN = "https://$HOST"
        const val SPACER = "lecturas-scroll-spacer"
        /** A re-layout waits this long after the last size change (the chrome's slide, a resize, a fold). */
        const val RELAYOUT_DELAY_MS = 80L
        /** The layout viewport is the view, at scale 1, never zoomable (see [inject]). */
        const val VIEWPORT = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no\"/>"
    }
}
