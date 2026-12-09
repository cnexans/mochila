package dev.lienzo.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit

/** Assets stored for a link preview ([LienzoStore.importPreviewAssets]). */
data class LinkPreviewAssets(val image: Asset? = null, val icon: Asset? = null)

/** How [Writer.applyLinkPreview] treats what the card already has. */
enum class LinkPreviewMode(override val raw: String) : RawEnum {
    /**
     * Completing a card just created: only empty fields are set (plus the placeholders `addItem` put there:
     * `siteName` = host, a video's `hqdefault` thumbnail). A title the user or agent gave is kept.
     */
    FILL("fill"),
    /**
     * "Actualizar vista previa": every preview field is replaced by the fresh value (a field the page no longer has
     * is cleared; the title only when there is a new one and the card's title was not typed, `titleEdited`). A preview that could not be fetched (`DERIVED`) only fills
     * empty fields, so a refresh while offline never loses data. When the page still declares an image but it could not
     * be downloaded (`declaredImageURL` set, `image` null), the stored image, its URL and the icon are kept.
     */
    REFRESH("refresh");

    companion object {
        fun from(raw: String): LinkPreviewMode? = entries.firstOrNull { it.raw == raw }
    }
}

/** Result of [LienzoStore.fillLinkPreview]. */
class LinkPreviewOutcome(
    /** The card after the write (null when it is gone). */
    val item: Item?,
    /** The resolved preview (null when previews are disabled or the URL is not http(s)). */
    val preview: LinkPreview?,
    /** Batch the changes went into (null when nothing changed). */
    val batch: Batch?,
    val changeCount: Int,
    /**
     * Why nothing was written, when it was not: `disabled`, `not_a_link`, `deleted`, `url_changed`, `batch_undone`,
     * `unchanged`. (`deleted` with `changeCount > 0`: the card was deleted while its preview loaded and the preview went
     * into the deleted card, for an undo of the delete.)
     */
    val skipped: String?,
) {
    val changed: Boolean get() = changeCount > 0
}

/**
 * Stores the preview's image and icon in the asset store (deduplicated by sha256). Call it outside a `write` (it
 * writes files). Bytes that cannot be stored are dropped.
 */
fun LienzoStore.importPreviewAssets(preview: LinkPreview): LinkPreviewAssets {
    fun store(i: PreviewImage?): Asset? = i?.let {
        runCatching { importAsset(it.data, originalName = it.originalName, mime = it.mime, requireImage = true) }.getOrNull()
    }
    return LinkPreviewAssets(store(preview.image), store(preview.icon))
}

/**
 * Resolves the preview of a link/video card and writes it, as ONE call apps share:
 *
 * ```kotlin
 * // 1. The gesture: the card appears at once (one batch = one undo step).
 * val r = store.write(Actor.USER, "Pegar enlace") { it.addLink(board, url) }
 * // 2. Later, off the main thread: the preview lands in the SAME batch, so undo removes card + preview.
 * val outcome = store.fillLinkPreview(r.value.id, Actor.USER, continuing = r.batch?.id, previewer = LinkPreviewer())
 * ```
 *
 * - `continuing`: batch of the card's creation (null = a new batch with `intent`). If that batch was undone meanwhile,
 *   nothing is written (`skipped = "batch_undone"`), unless the card was brought back since (redo): the preview then
 *   joins the batch that revived it ([revivalBatch]), so undoing that batch removes card and preview together.
 * - The card is re-read before writing: with another URL (`url_changed`) → skipped. Deleted (`deleted`): skipped, except
 *   in mode `FILL` continuing a batch (deleted while its preview loaded): the preview is then written into the deleted
 *   card, inside that batch, so undoing the delete brings it back complete (`item` stays null, `skipped = "deleted"`,
 *   `changeCount` counts the write).
 * - Network failures never throw (the preview falls back to a derived title); database errors do.
 */
suspend fun LienzoStore.fillLinkPreview(
    itemId: String,
    actor: String,
    continuing: String? = null,
    intent: String? = null,
    mode: LinkPreviewMode = LinkPreviewMode.FILL,
    previewer: LinkPreviewer,
): LinkPreviewOutcome {
    val intoDeleted = continuing != null && mode == LinkPreviewMode.FILL
    val (item, skip) = previewTarget(itemId, intoDeleted)
    if (item == null) return skip!!
    val preview = previewer.previewGuarded(item.content.url ?: "")
        ?: return LinkPreviewOutcome(if (item.deleted) null else item, null, null, 0, "disabled")
    return writeLinkPreview(itemId, preview, actor, continuing, intent, mode)
}

/** The card a preview is resolved for, or (null and) the outcome that skips it (`deleted`, `not_a_link`). */
private fun LienzoStore.previewTarget(itemId: String, intoDeleted: Boolean): Pair<Item?, LinkPreviewOutcome?> {
    fun skip(item: Item?, reason: String) = Pair<Item?, LinkPreviewOutcome?>(null, LinkPreviewOutcome(item, null, null, 0, reason))
    val item = item(itemId, includeDeleted = true)
    if (item == null || (item.deleted && !intoDeleted)) return skip(null, "deleted")
    if ((item.kind != ItemKind.LINK && item.kind != ItemKind.VIDEO) || item.content.url == null) {
        return if (item.deleted) skip(null, "deleted") else skip(item, "not_a_link")
    }
    return Pair(item, null)
}

/**
 * Previews of several cards, resolved concurrently (at most `maxConcurrent` at a time, default 4). Each one is written as
 * soon as it resolves (`continuing` as in [fillLinkPreview]; without it, the first write's new batch is continued by the
 * others, so the whole call is still one undo step): a slow host never keeps the other cards of a paste waiting. Returns
 * one outcome per id, in order (`changeCount` and `batch` are those of that card's write). `onWrite(index, outcome)` is
 * called right after each card's write (one at a time), so an app can show each card as it fills.
 */
suspend fun LienzoStore.fillLinkPreviews(
    itemIds: List<String>,
    actor: String,
    continuing: String? = null,
    intent: String? = null,
    mode: LinkPreviewMode = LinkPreviewMode.FILL,
    previewer: LinkPreviewer,
    maxConcurrent: Int = 4,
    onWrite: ((index: Int, outcome: LinkPreviewOutcome) -> Unit)? = null,
): List<LinkPreviewOutcome> {
    val intoDeleted = continuing != null && mode == LinkPreviewMode.FILL
    val outcomes = arrayOfNulls<LinkPreviewOutcome>(itemIds.size)
    val pending = ArrayList<Pair<Int, String>>()
    val targets = HashMap<Int, Item>()
    for ((i, id) in itemIds.withIndex()) {
        val (item, skip) = previewTarget(id, intoDeleted)
        if (item != null) { pending.add(i to (item.content.url ?: "")); targets[i] = item } else outcomes[i] = skip
    }
    var batch = continuing
    val writeLock = kotlinx.coroutines.sync.Mutex()
    val limit = Semaphore(maxOf(1, maxConcurrent))
    coroutineScope {
        pending.map { (i, u) ->
            async {
                val p = limit.withPermit { previewer.previewGuarded(u) }
                // Writes one at a time, in the order the previews resolve.
                writeLock.withLock {
                    outcomes[i] = if (p != null) {
                        val outcome = writeLinkPreview(itemIds[i], p, actor, batch, intent, mode)
                        if (continuing == null && batch == null) outcome.batch?.id?.let { batch = it }
                        onWrite?.invoke(i, outcome)
                        outcome
                    } else {
                        val current = item(itemIds[i])
                        LinkPreviewOutcome(current, null, null, 0, if (current == null && targets[i]?.deleted == true) "deleted" else "disabled")
                    }
                }
            }
        }.awaitAll()
    }
    return outcomes.map { it ?: LinkPreviewOutcome(null, null, null, 0, null) }
}

/**
 * [LinkPreviewer.preview], which never throws; should it anyway, this URL gets the title derived from it instead of
 * failing the other previews of its batch. Cancellation still propagates.
 */
internal suspend fun LinkPreviewer.previewGuarded(url: String): LinkPreview? = try {
    preview(url)
} catch (e: CancellationException) {
    throw e
} catch (e: Throwable) {
    if (isEnabled) unreadable(URLTools.normalize(url) ?: url) else null
}

/** Writes an already resolved preview (stores its assets first). See [fillLinkPreview]. */
fun LienzoStore.writeLinkPreview(
    itemId: String,
    preview: LinkPreview,
    actor: String,
    continuing: String? = null,
    intent: String? = null,
    mode: LinkPreviewMode = LinkPreviewMode.FILL,
): LinkPreviewOutcome {
    val assets = importPreviewAssets(preview)
    val intoDeleted = continuing != null && mode == LinkPreviewMode.FILL
    return try {
        val r = write(actor, intent, continuing) { w -> w.applyLinkPreviewChecked(itemId, preview, assets, mode, intoDeleted) }
        LinkPreviewOutcome(r.value.first, preview, r.batch, r.changeCount, r.value.second ?: (if (r.changeCount == 0) "unchanged" else null))
    } catch (e: LienzoException) {
        if (e.code != LienzoErrorCode.CONFLICT || continuing == null) throw e
        val revived = revivalBatch(itemId, continuing) ?: return LinkPreviewOutcome(item(itemId), preview, null, 0, "batch_undone")
        val r = write(actor, intent, revived, true) { w -> w.applyLinkPreviewChecked(itemId, preview, assets, mode, intoDeleted) }
        LinkPreviewOutcome(r.value.first, preview, r.batch, r.changeCount, r.value.second ?: (if (r.changeCount == 0) "unchanged" else null))
    }
}

/**
 * The batch that brought a card back after `undone` (a batch with a change on it) was undone: the newest change that
 * turned the card from deleted (or absent) into alive, if its batch is applied or pending and is not `undone` itself.
 * Null when the card is deleted now or was never brought back.
 */
internal fun LienzoStore.revivalBatch(itemId: String, undone: String): String? {
    if (item(itemId) == null) return null
    if (db.queryOne("SELECT 1 AS x FROM changes WHERE batch_id = ? AND entity = 'item' AND entity_id = ? LIMIT 1", undone, itemId) == null) return null
    for (change in db.query("SELECT * FROM changes WHERE entity = 'item' AND entity_id = ? ORDER BY seq DESC", itemId).map(::changeFromRow)) {
        val wasAlive = change.before?.let { it.bool("deleted") != true } ?: false
        val isAlive = change.after?.let { it.bool("deleted") != true } ?: false
        if (!isAlive || wasAlive) continue
        if (change.batchId == undone) return null
        val b = batch(change.batchId) ?: return null
        return if (b.status == BatchStatus.APPLIED || b.status == BatchStatus.PENDING) b.id else null
    }
    return null
}

/**
 * Writes a resolved preview into a link or video card (see [LinkPreviewMode]). Fields: link → `title`, `summary`,
 * `siteName`, `imageURL`, `imageAssetId`, `iconAssetId`, `contentType`; video → `title`, `channel`, `imageURL`,
 * `imageAssetId`. A link whose preview is a YouTube video becomes a video card. Throws `not_found` (card), `invalid`
 * (not a link/video, or the card's URL is not the preview's).
 */
fun Writer.applyLinkPreview(
    itemId: String,
    preview: LinkPreview,
    assets: LinkPreviewAssets = LinkPreviewAssets(),
    mode: LinkPreviewMode = LinkPreviewMode.FILL,
): Item = applyLinkPreviewTo(store.requireItem(itemId), preview, assets, mode)

/** [applyLinkPreview] on a card already read (it may be a deleted one: see [applyLinkPreviewChecked]). */
internal fun Writer.applyLinkPreviewTo(before: Item, preview: LinkPreview, assets: LinkPreviewAssets, mode: LinkPreviewMode): Item {
    val itemId = before.id
    if (before.kind != ItemKind.LINK && before.kind != ItemKind.VIDEO) {
        throw LienzoException.invalid("card $itemId is a ${before.kind.raw}, not a link", hint = "previews apply to link and video cards")
    }
    val url = before.content.url
    if (url == null || URLTools.normalize(url) != preview.url) {
        throw LienzoException.invalid("card $itemId now points to another URL than the preview")
    }
    val item = before.copy()
    var c = item.content
    val fresh = mode == LinkPreviewMode.REFRESH && preview.didFetch
    fun set(field: String?, value: String?, placeholder: String? = null): String? = when {
        fresh -> value
        value != null && (field == null || field == placeholder) -> value
        else -> field
    }
    val imageAsset = assets.image?.id
    val iconAsset = assets.icon?.id
    // A refresh whose image download failed (the page still declares one) keeps the stored image and icon.
    val keepImage = fresh && preview.image == null && preview.declaredImageURL != null && (c.imageAssetId != null || c.imageURL != null)
    val vid = preview.videoId
    if (preview.kind == ItemKind.VIDEO && vid != null) {
        if (item.kind == ItemKind.LINK) {
            item.kind = ItemKind.VIDEO
            if (item.w == ItemKind.LINK.defaultWidth) item.w = ItemKind.VIDEO.defaultWidth
            c = c.copy(summary = null, siteName = null, iconAssetId = null, contentType = null)
        }
        c = c.copy(videoId = vid)
        if (!(fresh && (preview.title == null || c.titleEdited == true))) c = c.copy(title = set(c.title, preview.title))
        c = c.copy(channel = set(c.channel, preview.channel))
        if (!keepImage || item.kind != before.kind) {
            c = c.copy(
                imageURL = set(c.imageURL, preview.imageURL, YouTube.thumbnailURL(vid)),
                imageAssetId = set(c.imageAssetId, imageAsset),
            )
        }
    } else {
        if (item.kind != ItemKind.LINK) throw LienzoException.invalid("card $itemId is a video; its preview is not")
        if (!(fresh && (preview.title == null || c.titleEdited == true))) c = c.copy(title = set(c.title, preview.title))
        c = c.copy(
            summary = set(c.summary, preview.summary),
            siteName = set(c.siteName, preview.siteName, ParsedUrl.parse(url)?.host),
            contentType = set(c.contentType, preview.contentType),
        )
        if (!keepImage) {
            c = c.copy(
                imageURL = set(c.imageURL, preview.imageURL),
                imageAssetId = set(c.imageAssetId, imageAsset),
                iconAssetId = set(c.iconAssetId, iconAsset),
            )
        }
    }
    item.content = c
    return commit(item, before)
}

/**
 * [applyLinkPreview] that reports instead of throwing when the card is gone or points elsewhere. With `intoDeleted` (a
 * fill continuing the card's creation), a card deleted meanwhile (its board still alive) still gets the preview, reported
 * as `(null, "deleted")`: undoing the delete then restores it with its preview (a late preview fill).
 */
internal fun Writer.applyLinkPreviewChecked(
    itemId: String,
    preview: LinkPreview,
    assets: LinkPreviewAssets,
    mode: LinkPreviewMode,
    intoDeleted: Boolean = false,
): Pair<Item?, String?> {
    val current = store.item(itemId, includeDeleted = intoDeleted) ?: return Pair(null, "deleted")
    val gone = current.deleted
    if (gone && store.board(current.boardId) == null) return Pair(null, "deleted")
    if (!(current.kind == ItemKind.LINK || (current.kind == ItemKind.VIDEO && preview.kind == ItemKind.VIDEO))) {
        return Pair(if (gone) null else current, if (gone) "deleted" else "not_a_link")
    }
    if (current.content.url?.let { URLTools.normalize(it) } != preview.url) return Pair(if (gone) null else current, if (gone) "deleted" else "url_changed")
    val before = recordedChangeCount
    val item = applyLinkPreviewTo(current, preview, assets, mode)
    if (gone) return Pair(null, "deleted")
    return Pair(item, if (recordedChangeCount == before) "unchanged" else null)
}
