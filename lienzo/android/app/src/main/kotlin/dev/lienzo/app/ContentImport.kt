package dev.lienzo.app

import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import dev.lienzo.core.Actor
import dev.lienzo.core.AssetInspector
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.ChangeOp
import dev.lienzo.core.EntityType
import dev.lienzo.core.Geometry
import dev.lienzo.core.Item
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.Placement
import dev.lienzo.core.PlacementDirection
import dev.lienzo.core.Rect
import dev.lienzo.core.StagedAssetData
import dev.lienzo.core.UndoReport
import dev.lienzo.core.Writer
import dev.lienzo.core.addImage
import dev.lienzo.core.addLink
import dev.lienzo.core.addNote
import dev.lienzo.core.batch
import dev.lienzo.core.batches
import dev.lienzo.core.changesInBatch
import dev.lienzo.core.undoBatch
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files
import java.security.DigestOutputStream
import java.security.MessageDigest

/**
 * A file another app handed us (photo picker, share sheet, Files), copied into the library's staging area and
 * hashed on the way: its bytes are never all in memory. [close] deletes the copy unless the asset store took it.
 */
class StagedFile(
    val staged: StagedAssetData,
    val name: String?,
    /** Type declared by the other app (`ContentResolver.getType`), if any (informative: the bytes decide). */
    val mime: String?,
    /** First bytes of the file (content sniffing). */
    val head: ByteArray,
) : Closeable {
    override fun close() {
        staged.file.delete()
        staged.file.parentFile?.takeIf { it.name.startsWith(STAGING_PREFIX) }?.delete()
    }

    companion object {
        const val STAGING_PREFIX = "share-"
    }
}

/** Card creation shared by the app and the share sheet ("Guardar en Lienzo"). */
object ContentImport {
    /** Largest file accepted as an image card (the asset store keeps the original bytes). */
    const val MAX_IMAGE_BYTES = 64L * 1024 * 1024

    /**
     * Intent of the batches in which earlier builds filled in a link card's preview after the card was saved. Previews
     * now join the card's own batch ([LinkPreviewFill]); libraries from those builds still have such batches, which
     * [undo] folds into the undo of the card's batch.
     */
    const val PREVIEW_INTENT = "vista previa del enlace"

    private const val HEAD_BYTES = 512
    private const val COPY_BUFFER = 64 * 1024

    /**
     * Copies a `content:`/`file:` URI into `<library>/.staging/share-*` (call off the main thread), hashing it on
     * the way, so any number of shared photos can be saved one at a time. Close the result when done (importing
     * it with [addImage] moves the file into the asset store).
     */
    fun stage(resolver: ContentResolver, uri: Uri, location: LibraryLocation): StagedFile {
        var name: String? = null
        var size: Long? = null
        if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
            runCatching {
                resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val n = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val s = c.getColumnIndex(OpenableColumns.SIZE)
                        if (n >= 0 && !c.isNull(n)) name = c.getString(n)
                        if (s >= 0 && !c.isNull(s)) size = c.getLong(s)
                    }
                }
            }
        } else {
            name = uri.lastPathSegment
        }
        val label = name ?: "el archivo"
        if ((size ?: 0) > MAX_IMAGE_BYTES) throw tooLarge(label)
        val parent = location.stagingDir
        if (!(parent.isDirectory || parent.mkdirs())) throw UserFacingException("no se pudo preparar la copia de «$label»")
        val dir = Files.createTempDirectory(parent.toPath(), StagedFile.STAGING_PREFIX).toFile()
        val file = File(dir, "data")
        try {
            val input = try {
                resolver.openInputStream(uri)
            } catch (e: FileNotFoundException) {
                null
            } ?: throw UserFacingException("no se puede leer «$label»")
            val digest = MessageDigest.getInstance("SHA-256")
            val head = ByteArrayOutputStream(HEAD_BYTES)
            var total = 0L
            input.use { inp ->
                DigestOutputStream(file.outputStream().buffered(COPY_BUFFER), digest).use { out ->
                    val buf = ByteArray(COPY_BUFFER)
                    while (true) {
                        val n = inp.read(buf)
                        if (n < 0) break
                        if (head.size() < HEAD_BYTES) head.write(buf, 0, minOf(n, HEAD_BYTES - head.size()))
                        out.write(buf, 0, n)
                        total += n
                        if (total > MAX_IMAGE_BYTES) throw tooLarge(label)
                    }
                }
            }
            if (total == 0L) throw UserFacingException("«$label» está vacío")
            val sha = digest.digest().joinToString("") { String.format("%02x", it.toInt() and 0xFF) }
            return StagedFile(StagedAssetData(file, sha, total), name, resolver.getType(uri), head.toByteArray())
        } catch (e: Throwable) {
            dir.deleteRecursively()
            throw e
        }
    }

    private fun tooLarge(label: String) =
        UserFacingException("«$label» es demasiado grande (máximo ${MAX_IMAGE_BYTES / (1024 * 1024)} MB)")

    /**
     * Image card from a staged file (the asset is deduplicated by sha256). The bytes decide whether it is an
     * image (as on the Mac, not the name or the type the other app declared), and before anything is stored:
     * a rejected file leaves no orphan asset.
     */
    fun addImage(w: Writer, boardId: String, file: StagedFile, placement: Placement): Item {
        val mime = AssetInspector.mimeType(file.head)
        if (!mime.startsWith("image/")) throw UserFacingException("«${file.name ?: "el archivo"}» no es una imagen")
        val asset = w.store.importAsset(file.staged, file.name, mime)
        return w.addImage(boardId, asset.id, null, placement = placement)
    }

    /**
     * Link or video card (YouTube URLs become video cards in the core), as the core's placeholder: URL, site = host
     * (a video: the standard thumbnail). Its preview follows in the same batch ([LinkPreviewFill]). A `title` given
     * here (the page title Chrome shares) is kept by the preview.
     */
    fun addLink(w: Writer, boardId: String, url: String, title: String?, placement: Placement): Item =
        w.addLink(boardId, url, title?.trim()?.ifBlank { null }, placement = placement)

    fun addNote(w: Writer, boardId: String, text: String, placement: Placement): Item = w.addNote(boardId, text, placement = placement)

    /**
     * [PREVIEW_INTENT] batches that only filled in cards `batchId` created or re-pointed to another URL, oldest
     * first: each must update nothing else, and start from the version that batch (or the previous preview) left.
     */
    fun previewFollowUps(store: LienzoStore, batchId: String): List<String> {
        val target = store.batch(batchId) ?: return emptyList()
        if (target.status != BatchStatus.APPLIED && target.status != BatchStatus.PENDING) return emptyList()
        val versions = HashMap<String, Int>()
        val pointed = HashSet<String>()
        for (c in store.changesInBatch(batchId)) {
            if (c.entity != EntityType.ITEM) continue
            c.afterVersion?.let { versions[c.entityId] = it }
            val url = c.after?.get("content")?.get("url")?.stringValue
            if (url != null && (c.op == ChangeOp.CREATE || c.before?.get("content")?.get("url")?.stringValue != url)) pointed += c.entityId
        }
        versions.keys.retainAll(pointed)
        if (versions.isEmpty()) return emptyList()
        val candidates = store.batches(status = BatchStatus.APPLIED, actor = Actor.USER, limit = FOLLOW_UP_SCAN)
            .filter { it.intent == PREVIEW_INTENT && it.createdAt >= target.createdAt && it.id != batchId }
            .asReversed()
        val result = ArrayList<String>()
        for (b in candidates) {
            val changes = store.changesInBatch(b.id)
            if (changes.isEmpty()) continue
            val follows = changes.all { c ->
                c.entity == EntityType.ITEM && c.op == ChangeOp.UPDATE &&
                    c.before?.get("version")?.doubleValue?.toInt().let { it != null && it == versions[c.entityId] }
            }
            if (!follows) continue
            for (c in changes) c.afterVersion?.let { versions[c.entityId] = it }
            result += b.id
        }
        return result
    }

    /**
     * Undoes a batch, together with the link previews that arrived after it ([previewFollowUps]): undoing the
     * addition of a link whose preview loaded a second later removes the card instead of reporting it as
     * "edited later". One write (the caller's batch); conflicts of every part are reported.
     */
    fun undo(w: Writer, batchId: String): UndoReport {
        val previews = previewFollowUps(w.store, batchId).asReversed().map { w.undoBatch(it) }
        val report = w.undoBatch(batchId)
        if (previews.isEmpty()) return report
        val conflicts = (previews.flatMap { it.conflicts } + report.conflicts).distinctBy { it.entity to it.entityId }
        return report.copy(conflicts = conflicts)
    }

    private const val FOLLOW_UP_SCAN = 200

    /**
     * Top-left corner for a `w`×`h` card centred on world point (`cx`, `cy`), moved right past cards it
     * would overlap (the same 30 px padding rule as the core's auto placement).
     */
    fun freeSpot(store: LienzoStore, boardId: String, cx: Double, cy: Double, w: Double, h: Double): Placement {
        val occupied = Geometry.frames(store.items(boardId)).values.toList()
        val target = Rect(cx - w / 2, cy - h / 2, w, h)
        val padded = target.inset(Geometry.PADDING)
        if (occupied.none { padded.intersects(it) }) return Placement.At(target.x, target.y)
        val p = Geometry.findSlot(w, h, occupied, Rect(target.x - Geometry.NEAR_GAP, target.y, 0.0, h), PlacementDirection.RIGHT)
        return Placement.At(p.x, p.y)
    }
}
