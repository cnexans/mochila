package dev.libreta.core

import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.Base64

/** The `.libreta` exchange format (LibretaCore `LibretaArchive`). */
object LibretaArchive {
    const val FORMAT = "libreta"
    const val UTI = "dev.libreta.notebook"
    const val MIME = "application/vnd.libreta+json"
    const val FILE_EXTENSION = "libreta"

    const val MAX_ARCHIVE_BYTES = 1 shl 30
    const val MAX_PAGES = 10_000
    const val MAX_ELEMENTS = 1_000_000
    const val MAX_ASSETS = 10_000
    const val MAX_ASSET_BYTES = 500 * 1024 * 1024

    /**
     * Carried images must already follow the rules every stored image follows (LibretaCore
     * `LibretaArchive.checkCarriedImage`): PNG or JPEG, at most 50 MB, no EXIF rotation, longest side ≤ 4096 px.
     * Returns the pixel size.
     */
    internal fun checkCarriedImage(file: File, mime: String): Pair<Int, Int> {
        if (file.length() > ImageImport.MAX_INPUT_BYTES) invalid("Una imagen del archivo .libreta es demasiado grande")
        if (mime != "image/png" && mime != "image/jpeg") throw notNormalized()
        val info = ImageHeaders.read(file.readBytes())
        if (info == null || info.width <= 0 || info.height <= 0) invalid("Una imagen del archivo .libreta no se puede abrir")
        if (info.width.toLong() * info.height.toLong() > ImageImport.MAX_INPUT_PIXELS) {
            invalid("Una imagen del archivo .libreta es demasiado grande")
        }
        if (maxOf(info.width, info.height) > ImageImport.MAX_SIDE || info.orientation != 1) throw notNormalized()
        return info.width to info.height
    }

    private fun notNormalized() = LibretaException(
        LibretaErrorCode.INVALID,
        "Una imagen del archivo .libreta no es válida: debe ser PNG o JPEG sin rotación y de hasta 4096 px de lado",
    )

    internal fun notebookJson(n: Notebook): JsonValue = jsonObj(
        "id" to n.id.json, "title" to n.title.json, "cover" to n.cover.json, "defaultPaper" to n.defaultPaper.json,
        "createdAt" to n.createdAt.json, "updatedAt" to n.updatedAt.json,
    )

    internal fun pageJson(p: Page): JsonValue = jsonObj(
        "id" to p.id.json, "sortKey" to p.sortKey.json, "paper" to p.paper.json, "background" to p.background.json,
        "bookmarked" to p.bookmarked.json, "createdAt" to p.createdAt.json, "updatedAt" to p.updatedAt.json,
    )
}

/** Outcome of [importNotebook]. */
data class ArchiveImportResult(
    val notebook: Notebook,
    val idMap: Map<String, String>,
    val pageCount: Int,
    val elementCount: Int,
    val assetCount: Int,
)

/**
 * The `.libreta` bytes of a notebook (deterministic: same state → same bytes on every platform). Holds the whole file
 * in memory: prefer [exportNotebook] to a stream or file for notebooks with large assets.
 */
fun LibretaStore.exportNotebook(id: String): ByteArray {
    val out = java.io.ByteArrayOutputStream()
    exportNotebook(id, out)
    return out.toByteArray()
}

/** Writes the `.libreta` of a notebook to `file` (replaced atomically; nothing is left behind on failure). */
fun LibretaStore.exportNotebook(id: String, file: File) {
    val dir = file.absoluteFile.parentFile
    val tmp = File(dir, ".${file.name}.${IdGenerator.make()}.tmp")
    try {
        FileOutputStream(tmp).use { fos ->
            val buffered = BufferedOutputStream(fos, 1 shl 20)
            exportNotebook(id, buffered)
            buffered.flush()
            fos.fd.sync()
        }
        if (!tmp.renameTo(file)) throw IOException("rename failed")
    } catch (e: IOException) {
        tmp.delete()
        throw LibretaException(LibretaErrorCode.IO, "No se puede escribir ${file.name}: ${e.message}")
    } catch (t: Throwable) {
        tmp.delete()
        throw t
    }
}

/**
 * Streams the `.libreta` of a notebook to `out` (not closed): exactly the canonical bytes, written piece by piece
 * (root keys in canonical order, each asset's base64 encoded from its file in chunks while its sha256 is checked).
 * On failure part of the file may already be written: write to a temporary destination.
 */
fun LibretaStore.exportNotebook(id: String, out: OutputStream) {
    read {
        val n = requireNotebook(id)
        val pages = pages(id)
        val assetOrder = ArrayList<String>()
        val seen = HashSet<String>()
        fun use(a: String?) {
            if (a == null || !seen.add(a)) return
            assetOrder.add(a)
        }
        // A notebook that is the live target of a link carries it (`link`, LibretaCore `exportLink`).
        val link = exportLink(n, pages)
        use(n.cover.imageAssetId)
        for (p in pages) {
            use(p.background.assetId)
            for (e in elements(p.id)) use(e.content.assetId)
        }
        fun text(s: String) = out.write(s.toByteArray(Charsets.UTF_8))
        text("{\"assets\":[")
        assetOrder.forEachIndexed { i, a ->
            val asset = requireAsset(a)
            text(if (i == 0) "{\"data\":\"" else ",{\"data\":\"")
            streamBase64(a, out)
            text("\",\"id\":${CanonicalJson.string(a.json)},\"mime\":${CanonicalJson.string(asset.mime.json)}}")
        }
        text("],\"elements\":[")
        var first = true
        for (p in pages) {
            for (e in elements(p.id)) {
                if (!first) text(",")
                first = false
                out.write(CanonicalJson.bytes(e.json))
            }
        }
        text("],\"format\":${CanonicalJson.string(LibretaArchive.FORMAT.json)},")
        if (link != null) {
            text("\"link\":")
            out.write(CanonicalJson.bytes(link.json))
            text(",")
        }
        text("\"notebook\":")
        out.write(CanonicalJson.bytes(LibretaArchive.notebookJson(n)))
        text(",\"pages\":[")
        pages.forEachIndexed { i, p ->
            if (i > 0) text(",")
            out.write(CanonicalJson.bytes(LibretaArchive.pageJson(p)))
        }
        text("],\"version\":${CanonicalJson.string(LibretaVersion.exchange(listOf(n.defaultPaper) + pages.map { it.paper }).json)}}")
    }
}

/** Base64 of an asset file in chunks of a multiple of 3 bytes (they concatenate to the whole encoding). */
private fun LibretaStore.streamBase64(id: String, out: OutputStream) {
    val digest = MessageDigest.getInstance("SHA-256")
    val encoder = Base64.getEncoder()
    val buf = ByteArray(3 * (1 shl 18))
    try {
        FileInputStream(assetFile(id)).use { input ->
            while (true) {
                // Fill the chunk completely (a short read would break the 3-byte alignment).
                var n = 0
                while (n < buf.size) {
                    val r = input.read(buf, n, buf.size - n)
                    if (r < 0) break
                    n += r
                }
                if (n == 0) break
                digest.update(buf, 0, n)
                out.write(encoder.encode(if (n == buf.size) buf else buf.copyOf(n)))
                if (n < buf.size) break
            }
        }
    } catch (e: IOException) {
        throw LibretaException(LibretaErrorCode.IO, "No se puede leer el recurso ${id.take(12)}: ${e.message}")
    }
    val hex = StringBuilder(64)
    for (x in digest.digest()) hex.append("%02x".format(x.toInt() and 0xFF))
    if (hex.toString() != id) throw LibretaException(LibretaErrorCode.IO, "El recurso ${id.take(12)} está dañado en la biblioteca")
}

/**
 * Imports a `.libreta` as a NEW notebook in `folderId` (LibretaCore `importNotebook`): everything validated first,
 * then written in one transaction. `preservingIds` keeps the file's ids and notebook timestamps. The bytes are read
 * as a stream (carried assets are decoded into temporary files); prefer the [File] or [InputStream] variants for
 * large files.
 */
fun LibretaStore.importNotebook(data: ByteArray, folderId: String? = null, preservingIds: Boolean = false): ArchiveImportResult =
    importNotebook(data, folderId, if (preservingIds) ArchiveIdPolicy.PRESERVE else ArchiveIdPolicy.FRESH)

/**
 * [importNotebook] with an explicit id policy (A11): `FRESH` and `PRESERVE` are `preservingIds` false / true;
 * `KEEP_WHEN_FREE` keeps every id of the file that this library does not have (and the notebook's timestamps, as
 * `PRESERVE`) and gives new ids to taken ones; `idMap` tells which.
 */
fun LibretaStore.importNotebook(data: ByteArray, folderId: String? = null, idPolicy: ArchiveIdPolicy): ArchiveImportResult {
    if (data.size > LibretaArchive.MAX_ARCHIVE_BYTES) invalid("El archivo .libreta es demasiado grande (máximo 1 GB)")
    return importNotebook(java.io.ByteArrayInputStream(data), folderId, idPolicy, null)
}

/** [importNotebook] reading a file as a stream (the way to import large files). */
fun LibretaStore.importNotebook(file: File, folderId: String? = null, preservingIds: Boolean = false): ArchiveImportResult {
    if (file.length() > LibretaArchive.MAX_ARCHIVE_BYTES) invalid("El archivo .libreta es demasiado grande (máximo 1 GB)")
    val input = try {
        FileInputStream(file)
    } catch (e: IOException) {
        throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${file.name}: ${e.message}")
    }
    return input.use { importNotebook(it, folderId, preservingIds) }
}

/** [importNotebook] from a stream (e.g. a content URI), read once; the stream is not closed. */
fun LibretaStore.importNotebook(input: InputStream, folderId: String? = null, preservingIds: Boolean = false): ArchiveImportResult =
    importNotebook(input, folderId, if (preservingIds) ArchiveIdPolicy.PRESERVE else ArchiveIdPolicy.FRESH, null)

/**
 * [importNotebook] with the receive side's hooks (Receive.kt). `restoresLink` false: a staging import ([appendPages])
 * never restores the file's `link`.
 */
internal fun LibretaStore.importNotebook(
    input: InputStream, folderId: String?, idPolicy: ArchiveIdPolicy, hooks: ArchiveImportHooks?, restoresLink: Boolean = true,
): ArchiveImportResult {
    val temp = location.makeTemporaryDir("import")
    try {
        return importArchive(input, temp, folderId, idPolicy, hooks, restoresLink)
    } finally {
        temp.deleteRecursively()
    }
}

private fun LibretaStore.importArchive(
    input: InputStream, temp: File, folderId: String?, idPolicy: ArchiveIdPolicy, hooks: ArchiveImportHooks?,
    restoresLink: Boolean,
): ArchiveImportResult {
    val preservingIds = idPolicy == ArchiveIdPolicy.PRESERVE
    val keepsTimestamps = idPolicy != ArchiveIdPolicy.FRESH
    val parser = ArchiveJsonParser(
        ArchiveInput(input, LibretaArchive.MAX_ARCHIVE_BYTES.toLong()), temp,
        (LibretaArchive.MAX_ASSET_BYTES / 3 + 1).toLong() * 4,
    )
    val root = try {
        parser.parseDocument()
    } catch (e: ArchiveJsonError) {
        invalid("El archivo no es una libreta válida (.libreta): no es JSON válido")
    }
    val obj = root.objectValue
    if (obj == null || obj["format"]?.stringValue != LibretaArchive.FORMAT) invalid("El archivo no es una libreta (.libreta)")
    val version = obj["version"]?.longValue
    if (version == null || version < 1) invalid("El archivo .libreta no indica una versión válida")
    if (version !in LibretaVersion.readableExchanges) invalid("El archivo .libreta es de una versión más nueva ($version)", hint = "Actualiza Libreta")
    val nbr = JsonReader(obj["notebook"], "libreta")
    // `elements` was spooled while parsing (an empty array stands in for it).
    val pagesJson = obj["pages"]?.arrayValue
    val elementsJson = obj["elements"]?.arrayValue
    val assetsJson = obj["assets"]?.arrayValue
    if (pagesJson == null || elementsJson == null || assetsJson == null) {
        invalid("El archivo .libreta está incompleto (faltan pages, elements o assets)")
    }
    val spool = parser.elements
    if (pagesJson.size > LibretaArchive.MAX_PAGES) invalid("El archivo .libreta tiene demasiadas páginas (${pagesJson.size})")
    if (spool.count > LibretaArchive.MAX_ELEMENTS) invalid("El archivo .libreta tiene demasiados elementos (${spool.count})")
    if (assetsJson.size > LibretaArchive.MAX_ASSETS) invalid("El archivo .libreta tiene demasiados recursos (${assetsJson.size})")

    val title = Titles.forCreation(nbr.string("title"), Titles.UNTITLED_NOTEBOOK)
    val cover = CoverSpec.fromJson(nbr.value("cover"))
    val defaultPaper = PaperSpec.fromJson(nbr.value("defaultPaper"))
    val oldNotebookId = nbr.string("id")
    val assigned = HashSet<String>()
    fun newId(old: String): String = when (idPolicy) {
        ArchiveIdPolicy.FRESH -> IdGenerator.make()
        ArchiveIdPolicy.PRESERVE -> {
            if (!IdGenerator.isId(old)) invalid("Id no válido en el archivo: $old")
            old
        }
        ArchiveIdPolicy.KEEP_WHEN_FREE -> {
            if (IdGenerator.isId(old) && !assigned.contains(old) && !idIsTaken(old)) {
                assigned.add(old)
                old
            } else {
                var id = IdGenerator.make()
                while (assigned.contains(id)) id = IdGenerator.make()
                assigned.add(id)
                id
            }
        }
    }

    val idMap = LinkedHashMap<String, String>()
    idMap[oldNotebookId] = newId(oldNotebookId)
    val notebookId = idMap.getValue(oldNotebookId)
    val pages = ArrayList<Page>()
    pagesJson.forEachIndexed { i, pj ->
        val r = JsonReader(pj, "página ${i + 1}")
        val oldId = r.string("id")
        if (idMap[oldId] != null) invalid("Página repetida en el archivo: $oldId")
        val nid = newId(oldId)
        idMap[oldId] = nid
        val key = r.string("sortKey")
        if (!SortKey.isValid(key)) throw r.fail("sortKey", "no válida")
        pages.add(
            Page(
                nid, notebookId, key, PaperSpec.fromJson(r.value("paper")), PageBackground.fromJson(r.value("background")),
                r.bool("bookmarked", false), r.long("createdAt"), r.long("updatedAt"),
            ),
        )
    }
    if (pages.isEmpty()) invalid("El archivo .libreta no tiene páginas")
    val pageIds = pages.map { it.id }.toSet()
    // The link of a moved received notebook (`link`), validated with the rest of the file.
    val link = obj["link"]?.takeIf { !it.isNull }?.let { l ->
        ArchiveLink.fromJson(l, pagesJson.mapNotNull { it["id"]?.stringValue }.toSet())
    }

    // Elements, read back from the spool one at a time: validated and given their ids here, rebuilt (the same way)
    // when they are inserted, so the whole list is never in memory.
    fun element(ej: JsonValue, r: JsonReader, id: String, page: String): Element {
        val mutable = LinkedHashMap(ej.objectValue ?: throw r.fail("", "no es un objeto"))
        mutable["id"] = id.json
        mutable["pageId"] = page.json
        val parsed = Element.fromJson(JsonValue.Obj(mutable))
        if (!SortKey.isValid(parsed.zKey)) throw r.fail("zKey", "no válida")
        // Hostile cached formulas (over the SVG parsing budget) are dropped: typeset again or shown as TeX.
        var content = parsed.content.droppingOverBudgetMath()
        // Pencil strokes given a new id keep the grain they were drawn with.
        val old = ej["id"]?.stringValue
        if (old != null && old != id) content = content.keepingGrain(old)
        return parsed.copy(content = content)
    }
    val elementIds = ArrayList<String>(spool.count)
    val elementAssets = LinkedHashSet<String>()
    spool.forEach { i, ej ->
        val r = JsonReader(ej, "elemento ${i + 1}")
        val oldId = r.string("id")
        if (idMap[oldId] != null) invalid("Elemento repetido en el archivo: $oldId")
        val page = idMap[r.string("pageId")]
        if (page == null || !pageIds.contains(page)) throw r.fail("pageId", "no es una página del archivo")
        val nid = newId(oldId)
        idMap[oldId] = nid
        val e = element(ej, r, nid, page)
        elementIds.add(nid)
        e.content.assetId?.let { elementAssets.add(it) }
    }

    class Blob(val id: String, val mime: String, val file: File)
    val assetBlobs = ArrayList<Blob>()
    assetsJson.forEachIndexed { i, aj ->
        val r = JsonReader(aj, "recurso ${i + 1}")
        val id = r.string("id")
        val mime = r.string("mime")
        r.string("data")
        val blob = parser.carried[i] ?: throw r.fail("data", "no es base64 válido")
        if (!IdGenerator.isAssetId(id)) throw r.fail("id", "no es un sha256")
        if (blob.tooLarge) invalid("El recurso ${id.take(12)} es demasiado grande")
        if (!blob.canonical || blob.byteCount == 0L) throw r.fail("data", "no es base64 válido")
        if (blob.sha256 != id) invalid("El recurso ${id.take(12)} está dañado (su sha256 no coincide)")
        assetBlobs.add(Blob(id, mime, blob.file))
    }
    val carried = assetBlobs.map { it.id }.toSet()
    val needed = ArrayList<String>()
    cover.imageAssetId?.let { needed.add(it) }
    needed += pages.mapNotNull { it.background.assetId }
    needed += elementAssets
    for (a in needed) {
        if (!carried.contains(a) && asset(a) == null) invalid("Falta un recurso en el archivo .libreta (${a.take(12)})")
    }

    // Check every new asset (PDFs open; images follow the stored-image rules), then move them into place.
    class ToStore(val id: String, val file: File, val mime: String, val width: Int?, val height: Int?, val pageCount: Int?)
    val toStore = ArrayList<ToStore>()
    val checked = HashSet<String>()
    for (blob in assetBlobs) {
        if (asset(blob.id) != null || !checked.add(blob.id)) continue
        val sniffed = AssetInspector.mimeType(blob.file)
        if (sniffed == "application/pdf") {
            val count = MemoryBudget.loadWhole(blob.file, "Un PDF del archivo .libreta") { AssetInspector.pdfPageCount(it) }
                ?: invalid("Un PDF del archivo .libreta no se puede abrir")
            toStore.add(ToStore(blob.id, blob.file, sniffed, null, null, count))
        } else if (sniffed.startsWith("image/")) {
            val size = LibretaArchive.checkCarriedImage(blob.file, sniffed)
            toStore.add(ToStore(blob.id, blob.file, sniffed, size.first, size.second, null))
        } else {
            invalid("Un recurso del archivo .libreta no es una imagen ni un PDF")
        }
    }
    // The receive side (Receive.kt) checks `append` once the whole file is valid, before anything is stored; it may
    // name the notebook to create.
    val titleOverride = hooks?.inspect(obj, pagesJson.map { it["id"]?.stringValue ?: "" })
    for (a in toStore) storeAsset(a.file, a.id, a.mime, a.width, a.height, a.pageCount)

    val result = write {
        if (folderId != null) {
            val f = requireFolder(folderId)
            if (f.deletedAt != null) invalid("La carpeta está en la Papelera")
        }
        if (preservingIds) {
            for (id in listOf(notebookId) + pages.map { it.id } + elementIds) {
                val taken = db.scalarInt(
                    "SELECT (SELECT COUNT(*) FROM notebooks WHERE id = ?1) + (SELECT COUNT(*) FROM pages WHERE id = ?1)\n" +
                        "     + (SELECT COUNT(*) FROM elements WHERE id = ?1)",
                    id,
                )
                if (taken > 0) invalid("El id $id ya existe en la biblioteca")
            }
        }
        val last = db.queryOne("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS ?", folderId)?.string("k")
        val t = now()
        val created = if (keepsTimestamps) nbr.long("createdAt") else t
        val updated = if (keepsTimestamps) nbr.long("updatedAt") else t
        val n = Notebook(
            notebookId, folderId, titleOverride ?: title, cover, defaultPaper, false, SortKey.between(last, null), created, updated,
            null, null, null,
        )
        insertNotebookRow(n)
        validateCover(cover)
        for (p in pages) {
            validateBackground(p.background)
            insertPageRow(p)
        }
        val imageAssets = HashSet<String>()
        spool.forEach { i, ej ->
            val r = JsonReader(ej, "elemento ${i + 1}")
            val e = element(ej, r, elementIds[i], idMap.getValue(r.string("pageId")))
            val a = e.content.assetId
            if (a != null && !imageAssets.contains(a)) {
                if (asset(a)?.mime?.startsWith("image/") != true) invalid("El recurso ${a.take(12)} no es una imagen")
                imageAssets.add(a)
            }
            insertElementRow(e)
        }
        if (keepsTimestamps) untouch(n.id)
        // Receive: the staged notebook's pages go where `append` says (inside this transaction).
        val received = hooks?.finish(n, idMap)
        // A plain import (not a receive) restores the link when no live notebook holds its key.
        if (received == null && restoresLink && link != null) restoreLink(link, n.id, idMap)
        ArchiveImportResult(requireNotebook(received ?: n.id), idMap, pages.size, elementIds.size, assetBlobs.size)
    }
    if (hooks?.reindexedInTransaction != true) reindexPdfText(result.notebook.id)
    return result
}

/**
 * Re-extracts the search text of every PDF-backed page of a notebook (a failure, or a PDF too large for this heap,
 * leaves the page without text).
 */
internal fun LibretaStore.reindexPdfText(notebookId: String) {
    val cache = HashMap<String, List<String>>()
    for (p in pages(notebookId)) {
        val bg = p.background as? PageBackground.Pdf ?: continue
        val texts = cache.getOrPut(bg.assetId) {
            if (!MemoryBudget.fits(assetFile(bg.assetId).length())) return@getOrPut emptyList()
            runCatching { PdfTextExtractor.pageTexts(assetData(bg.assetId)) }.getOrDefault(emptyList())
        }
        if (bg.pageIndex < texts.size && texts[bg.pageIndex].isNotEmpty()) setPageText(p.id, texts[bg.pageIndex])
    }
}
