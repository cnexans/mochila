package dev.lienzo.app

import android.content.Context
import dev.lienzo.core.ArXiv
import dev.lienzo.core.Item
import dev.lienzo.core.ItemContent
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.LinkPreviewMode
import dev.lienzo.core.LinkPreviewOutcome
import dev.lienzo.core.LinkPreviewer
import dev.lienzo.core.URLTools
import dev.lienzo.core.YouTube
import dev.lienzo.core.fillLinkPreviews
import dev.lienzo.core.jsonObject
import java.io.File

// Link previews in the app (docs/SPEC.md "Link previews", CA19). A pasted, shared or added URL becomes a card AT ONCE
// (the core's placeholder: URL, site = host; YouTube → video card). Its preview (title, image, site icon, PDF first
// page) is resolved off the main thread by the core's `LinkPreviewer` and written into the SAME batch as the card
// (`fillLinkPreviews(continuing = batch)`), so one undo removes card and preview together. Images live in the asset
// store (`imageAssetId` / `iconAssetId`): previews show offline and travel inside `.lienzo` files.

/** Display rules of link and video cards (pure: unit-tested on the JVM). */
object LinkDisplay {
    /** Host without `www.` ("example.com"), or null for URLs without a host. */
    fun domain(url: String?): String? {
        val host = url?.let { URLTools.host(it) }?.takeIf { it.isNotEmpty() } ?: return null
        return if (host.startsWith("www.")) host.removePrefix("www.") else host
    }

    /** Title of a link/video card: its title, else the URL without scheme, `www.` or a trailing slash. */
    fun title(content: ItemContent, fallback: String): String {
        content.title?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        val url = content.url?.takeIf { it.isNotEmpty() } ?: return fallback
        var t = url
        for (p in listOf("https://", "http://")) if (t.lowercase().startsWith(p)) t = t.substring(p.length)
        if (t.lowercase().startsWith("www.")) t = t.substring(4)
        return t.removeSuffix("/").ifEmpty { fallback }
    }

    /** True for links to PDF files (`contentType` from the preview; a `.pdf` or arXiv `/pdf/` URL while loading). */
    fun isPdf(content: ItemContent): Boolean {
        content.contentType?.let { return it.lowercase().startsWith("application/pdf") }
        val url = content.url ?: return false
        val path = url.substringAfter("://", "").substringAfter('/', "").substringBefore('?').substringBefore('#').lowercase()
        return path.endsWith(".pdf") || (ArXiv.paperId(url) != null && ArXiv.isPDF(url))
    }

    /**
     * "Site · domain" (the site alone when it already is the domain); "PDF · domain" for PDFs whose site is the host;
     * the domain while there is no site name.
     */
    fun siteText(content: ItemContent): String {
        val domain = domain(content.url)
        val site = content.siteName?.trim()?.takeIf { it.isNotEmpty() }
        val pdf = isPdf(content)
        if (site != null) {
            val bare = if (site.lowercase().startsWith("www.")) site.substring(4) else site
            if (domain != null && !bare.equals(domain, ignoreCase = true)) return "$site · $domain"
            return if (pdf) "PDF · $bare" else bare
        }
        if (pdf) return domain?.let { "PDF · $it" } ?: "PDF"
        return domain ?: "Enlace"
    }

    /** "YouTube · <channel>" (older cards kept the channel in `summary`). */
    fun videoSource(content: ItemContent): String {
        val channel = listOf(content.channel, content.summary).firstNotNullOfOrNull { it?.trim()?.takeIf { s -> s.isNotEmpty() } }
        return if (channel != null) "YouTube · $channel" else "YouTube"
    }

    /**
     * Where a card's preview image can come from, best first: the stored copy (works offline and after a `.lienzo`
     * import), then the remote image it came from (video: the standard thumbnail of its id) when the network may be
     * used. The card tries the next one when one fails to load.
     */
    fun imageSources(item: Item, file: (String) -> File?, remote: Boolean): List<Any> {
        val c = item.content
        val stored = c.imageAssetId?.let(file)
        val url = if (!remote) null else when (item.kind) {
            ItemKind.VIDEO -> c.imageURL?.takeIf(::isWebUrl) ?: (c.videoId ?: c.url?.let { YouTube.videoId(it) })?.let { YouTube.thumbnailURL(it) }
            else -> c.imageURL?.takeIf(::isWebUrl)
        }
        return listOfNotNull(stored, url)
    }

    /** The stored site icon (only drawn on cards without a preview image). */
    fun iconSource(item: Item, file: (String) -> File?): File? = item.content.iconAssetId?.let(file)

    /** True when a card already shows a complete preview: a title plus a stored image or site icon. */
    fun hasPreview(item: Item): Boolean {
        val c = item.content
        if (c.title.isNullOrEmpty()) return false
        return c.imageAssetId != null || c.iconAssetId != null
    }

    private fun isWebUrl(s: String): Boolean = s.startsWith("https://", ignoreCase = true) || s.startsWith("http://", ignoreCase = true)
}

/**
 * Previews that were started but may not have been written: the process died while the page loaded (Android kills
 * apps in the background), or the share sheet closed before the preview arrived. Kept outside the library (app
 * preferences), so the app completes them the next time it is in front (`LibraryViewModel.observeChanges`), still in
 * the batch that created the card. Entries are per library (its path), removed once the preview was written (or
 * found unnecessary) and forgotten after [MAX_AGE_SECONDS]. Port of the Mac/iPad `LinkPreviewQueue`.
 *
 * `load`/`save` hold the serialized entries (SharedPreferences in the app, a variable in tests).
 */
class LinkPreviewQueue(
    private val load: () -> String?,
    private val save: (String?) -> Unit,
    private val clock: () -> Double = { System.currentTimeMillis() / 1000.0 },
) {
    data class Entry(
        /** `LibraryLocation.path` of the library holding the card. */
        val library: String,
        val itemId: String,
        /** Batch that created the card (the preview joins it: one undo step). Null = its own batch. */
        val batchId: String?,
        val addedAt: Double,
    )

    private val lock = Any()

    /** Entries of `library` that have not expired, oldest first. */
    fun entries(library: String): List<Entry> = synchronized(lock) {
        val now = clock()
        read().filter { it.library == library && now - it.addedAt < MAX_AGE_SECONDS }
    }

    fun add(itemIds: List<String>, batchId: String?, library: String) = synchronized(lock) {
        if (itemIds.isEmpty()) return@synchronized
        val now = clock()
        val ids = itemIds.toSet()
        val kept = read().filter { !(it.library == library && it.itemId in ids) && now - it.addedAt < MAX_AGE_SECONDS }
        write((kept + itemIds.map { Entry(library, it, batchId, now) }).takeLast(MAX_ENTRIES))
    }

    fun remove(itemIds: Collection<String>, library: String) = synchronized(lock) {
        if (itemIds.isEmpty()) return@synchronized
        val ids = itemIds.toSet()
        val all = read()
        val kept = all.filter { !(it.library == library && it.itemId in ids) }
        if (kept.size != all.size) write(kept)
    }

    /**
     * Runs `block` (resolving and writing the previews of `itemIds`) with the cards recorded first, so a process that
     * dies meanwhile leaves them for the next start; they are removed when `block` returns (written, or nothing left
     * to write). While it runs the ids are "in flight": [resumable] skips them, so the app does not fetch a preview
     * the share sheet is still fetching in the same process.
     */
    suspend fun <T> tracking(library: String, itemIds: List<String>, batchId: String?, block: suspend () -> T): T {
        add(itemIds, batchId, library)
        val keys = itemIds.map { "$library\u0000$it" }
        synchronized(inFlight) { inFlight.addAll(keys) }
        try {
            val result = block()
            remove(itemIds, library)
            return result
        } finally {
            synchronized(inFlight) { keys.forEach { inFlight.remove(it) } }
        }
    }

    /** Entries of `library` not being filled right now in this process. */
    fun resumable(library: String): List<Entry> {
        val all = entries(library)
        return synchronized(inFlight) { all.filter { "$library\u0000${it.itemId}" !in inFlight } }
    }

    private fun read(): List<Entry> {
        val text = runCatching { load() }.getOrNull() ?: return emptyList()
        return runCatching {
            Json.parse(text)["entries"]?.let { (it as? JsonValue.Arr)?.items }.orEmpty().mapNotNull { e ->
                Entry(
                    library = e["library"]?.stringValue ?: return@mapNotNull null,
                    itemId = e["itemId"]?.stringValue ?: return@mapNotNull null,
                    batchId = e["batchId"]?.stringValue,
                    addedAt = e["addedAt"]?.doubleValue ?: return@mapNotNull null,
                )
            }
        }.getOrDefault(emptyList())
    }

    private fun write(entries: List<Entry>) {
        if (entries.isEmpty()) {
            save(null)
            return
        }
        val json = jsonObject(
            "entries" to entries.map { jsonObject("library" to it.library, "itemId" to it.itemId, "batchId" to it.batchId, "addedAt" to it.addedAt) },
        )
        save(Json.encode(json))
    }

    companion object {
        /** A preview still missing after a day is not retried any more ("Actualizar vista previa" still works). */
        const val MAX_AGE_SECONDS = 24.0 * 60 * 60
        const val MAX_ENTRIES = 200
        private const val PREFS_KEY = "pendingLinkPreviews"

        /** `library\0itemId` of the previews being filled in this process (any queue instance). */
        private val inFlight = HashSet<String>()

        @Volatile
        private var shared: LinkPreviewQueue? = null

        /** The app's queue (its preferences), shared by the main screen and the share sheet. */
        fun shared(context: Context): LinkPreviewQueue = shared ?: synchronized(this) {
            shared ?: run {
                val prefs = context.applicationContext.getSharedPreferences("lienzo", Context.MODE_PRIVATE)
                LinkPreviewQueue(
                    load = { prefs.getString(PREFS_KEY, null) },
                    save = { v -> prefs.edit().apply { if (v == null) remove(PREFS_KEY) else putString(PREFS_KEY, v) }.commit() },
                ).also { shared = it }
            }
        }
    }
}

/** Writing previews from the app (main screen and share sheet). */
object LinkPreviewFill {
    /** Intent of a preview written in its own batch (a card from an older build completed later). */
    const val INTENT = "Vista previa del enlace"

    /** Intent of "Actualizar vista previa" (its own batch, undoable). */
    const val REFRESH_INTENT = "Actualizar vista previa"

    /**
     * Resolves and writes the previews of `itemIds` (link and video cards; others are ignored), continuing
     * `continuing` (the batch that created them: one undo step) or, when null, in a new batch. Recorded in `queue`
     * while it runs (fills only: a refresh that dies is simply not done). Call off the main thread; network problems
     * never throw (the preview falls back to a title derived from the URL), database errors do.
     */
    suspend fun fill(
        store: LienzoStore,
        itemIds: List<String>,
        continuing: String?,
        previewer: LinkPreviewer,
        queue: LinkPreviewQueue?,
        mode: LinkPreviewMode = LinkPreviewMode.FILL,
        intent: String = if (mode == LinkPreviewMode.REFRESH) REFRESH_INTENT else INTENT,
    ): List<LinkPreviewOutcome> {
        if (itemIds.isEmpty() || !previewer.isEnabled) return emptyList()
        val run: suspend () -> List<LinkPreviewOutcome> = {
            store.fillLinkPreviews(itemIds, dev.lienzo.core.Actor.USER, continuing, intent, mode, previewer)
        }
        return if (queue != null && mode == LinkPreviewMode.FILL) queue.tracking(store.location.path, itemIds, continuing, run) else run()
    }

    /** Ids of the link and video cards among `items`. */
    fun linkIds(items: List<Item>): List<String> = items.filter { it.kind == ItemKind.LINK || it.kind == ItemKind.VIDEO }.map { it.id }

    /** What one card's "Actualizar vista previa" gave, as [refreshMessage] reads it (Mac/iPad: `AppModel.RefreshResult`). */
    data class RefreshResult(
        /** Something was written. */
        val changed: Boolean,
        /** The card was gone. */
        val deleted: Boolean = false,
        /** The page could not be read (only a preview derived from the URL). */
        val unread: Boolean = false,
        /** The page declares an image that could not be downloaded (the core keeps the stored one). */
        val imageFailed: Boolean = false,
        /** The card (after the write) still has a stored image. */
        val hasStoredImage: Boolean = false,
    ) {
        companion object {
            fun of(outcome: LinkPreviewOutcome): RefreshResult {
                val p = outcome.preview
                return RefreshResult(
                    changed = outcome.changed,
                    deleted = outcome.skipped == "deleted",
                    unread = p != null && !p.didFetch,
                    imageFailed = p != null && p.didFetch && p.image == null && p.declaredImageURL != null,
                    hasStoredImage = outcome.item?.content?.imageAssetId != null,
                )
            }
        }
    }

    /**
     * What "Actualizar vista previa" tells the user once the previews are back (same rules as Mac/iPad's
     * `AppModel.refreshMessage`, plus Android's own "updated" and "gone" messages):
     * - nothing written and the card is gone: "La tarjeta ya no existe";
     * - nothing written and the page could not be read: "No se pudo obtener la vista previa del enlace";
     * - the page still declares an image that could not be downloaded (the core keeps the stored one): "No se pudo
     *   descargar la imagen; se mantiene la anterior" (or "…de la vista previa" when the card has none), also when the
     *   title or summary did change;
     * - something written: "Vista previa actualizada";
     * - nothing new: "La vista previa ya está al día".
     */
    fun refreshMessage(results: List<RefreshResult>): String {
        val changed = results.any { it.changed }
        if (!changed && results.any { it.deleted }) return "La tarjeta ya no existe"
        if (!changed && results.any { it.unread }) return "No se pudo obtener la vista previa del enlace"
        results.firstOrNull { it.imageFailed }?.let { failed ->
            return if (failed.hasStoredImage) "No se pudo descargar la imagen; se mantiene la anterior"
            else "No se pudo descargar la imagen de la vista previa"
        }
        return if (changed) "Vista previa actualizada" else "La vista previa ya está al día"
    }
}
