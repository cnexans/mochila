package dev.libreta.core

import java.io.ByteArrayOutputStream
import java.io.OutputStream

// Archive APIs for sending apps (ArchiveAppend itself lives in Receive.kt) (docs/SPEC.md «Core additions for Lecturas», A11) and permanent deletion without the
// Papelera (A12): the Kotlin side of LibretaCore's `LibretaArchive+Senders.swift`. Libreta's own app never calls them:
// `exportNotebook` output is unchanged and never carries `append`.

/** How [importNotebook] / [appendPages] assign ids (A11; LibretaCore `ArchiveIdPolicy`). */
enum class ArchiveIdPolicy {
    /** New ids for the notebook, pages and elements (an ordinary import). */
    FRESH,

    /** The file's ids, which must be free (restores, conformance): `preservingIds = true`. */
    PRESERVE,

    /** The file's ids when this library does not have them, new ones otherwise (`idMap` tells which). */
    KEEP_WHEN_FREE,
}

/**
 * Adds the pages of a `.libreta` (validated exactly as [importNotebook] does) after the last page of `notebookId`, in
 * file order, with their elements, assets (stored once per sha256) and search text. Ids follow `idPolicy`; returns the
 * archive id → stored id map for its pages and elements. Not an operation of the undo log; one transaction. The file's
 * `link` is never restored here.
 */
@LibretaInternalApi
fun LibretaStore.appendPages(fromArchive: ByteArray, into: String, idPolicy: ArchiveIdPolicy = ArchiveIdPolicy.FRESH): Map<String, String> {
    if (fromArchive.size > LibretaArchive.MAX_ARCHIVE_BYTES) {
        throw LibretaException(LibretaErrorCode.INVALID, "El archivo .libreta es demasiado grande (máximo 1 GB)")
    }
    return write {
        val target = requireNotebook(into)
        // Imported as a staging notebook in the same transaction, then its pages move to the target.
        val staged = importNotebook(java.io.ByteArrayInputStream(fromArchive), null, idPolicy, null, restoresLink = false)
        val stagingId = staged.notebook.id
        val moved = pages(stagingId)
        val last = db.queryOne("SELECT MAX(sort_key) AS k FROM pages WHERE notebook_id = ?", target.id)?.string("k")
        val keys = SortKey.between(last, null, moved.size)
        moved.forEachIndexed { i, before -> updatePageRow(before.copy(notebookId = target.id, sortKey = keys[i]), before) }
        db.run("UPDATE search_docs SET notebook_id = ? WHERE notebook_id = ? AND page_id IS NOT NULL", target.id, stagingId)
        db.run("DELETE FROM notebooks WHERE id = ?", stagingId)
        untouch(stagingId)
        touch(target.id)
        staged.idMap.filterValues { it != stagingId }
    }
}

/**
 * A `.libreta` holding only `pageIds` (live pages of the notebook, written in notebook order; any other id is
 * `not_found`) and, when given, the top-level `append` object (validated first: its items must name exactly those
 * pages in that order). Canonical and deterministic like [exportNotebook]; byte-identical to Swift's `exportPages`.
 */
@LibretaInternalApi
fun LibretaStore.exportPages(notebookId: String, pageIds: List<String>, append: ArchiveAppend? = null): ByteArray {
    val out = ByteArrayOutputStream()
    exportPages(notebookId, pageIds, append, out)
    return out.toByteArray()
}

@LibretaInternalApi
fun LibretaStore.exportPages(notebookId: String, pageIds: List<String>, append: ArchiveAppend?, out: OutputStream) {
    read {
        val n = requireNotebook(notebookId)
        val live = pages(notebookId)
        val liveIds = live.map { it.id }.toHashSet()
        val wanted = HashSet<String>()
        for (pid in pageIds) {
            if (pid !in liveIds) throw LibretaException.notFound("la página", pid)
            wanted.add(pid)
        }
        val pages = live.filter { it.id in wanted }
        if (pages.isEmpty()) throw LibretaException(LibretaErrorCode.INVALID, "No hay páginas para exportar")
        append?.validate(pages.map { it.id })
        val assetOrder = ArrayList<String>()
        val seen = HashSet<String>()
        fun use(a: String?) {
            if (a == null || !seen.add(a)) return
            assetOrder.add(a)
        }
        use(n.cover.imageAssetId)
        for (p in pages) {
            use(p.background.assetId)
            for (e in elements(p.id)) use(e.content.assetId)
        }
        fun text(s: String) = out.write(s.toByteArray(Charsets.UTF_8))
        if (append != null) {
            text("{\"append\":")
            out.write(CanonicalJson.bytes(append.json))
            text(",\"assets\":[")
        } else {
            text("{\"assets\":[")
        }
        assetOrder.forEachIndexed { i, a ->
            val asset = requireAsset(a)
            text(if (i == 0) "{\"data\":\"" else ",{\"data\":\"")
            out.write(java.util.Base64.getEncoder().encode(assetFile(a).readBytes()))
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
        text("],\"format\":${CanonicalJson.string(LibretaArchive.FORMAT.json)},\"notebook\":")
        out.write(CanonicalJson.bytes(LibretaArchive.notebookJson(n)))
        text(",\"pages\":[")
        pages.forEachIndexed { i, p ->
            if (i > 0) text(",")
            out.write(CanonicalJson.bytes(LibretaArchive.pageJson(p)))
        }
        text("],\"version\":${CanonicalJson.string(LibretaVersion.exchange(listOf(n.defaultPaper) + pages.map { it.paper }).json)}}")
    }
}

/**
 * Creates a notebook with the given `id` (a sender's deterministic id, e.g. Lecturas' per-book notes notebook), last
 * in manual order of the library's root, with one first page of `paper` whose id is `firstPageId` (or a new one).
 * `conflict` when a notebook, page or element already has either id; `invalid` for malformed ids.
 */
@LibretaInternalApi
fun LibretaStore.createNotebook(
    id: String, title: String, cover: CoverSpec = CoverSpec.default, paper: PaperSpec = PaperSpec.default,
    firstPageId: String? = null,
): Pair<Notebook, Page> {
    if (!IdGenerator.isId(id) || (firstPageId != null && !IdGenerator.isId(firstPageId)) || firstPageId == id) {
        throw LibretaException(LibretaErrorCode.INVALID, "Id no válido")
    }
    return write {
        for (x in listOfNotNull(id, firstPageId)) {
            if (idIsTaken(x)) throw LibretaException(LibretaErrorCode.CONFLICT, "Ya hay algo con el id $x")
        }
        validateCover(cover)
        val p = PaperSpec.fromJson(paper.json)
        val last = lastSortKey("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS NULL")
        val t = now()
        val n = Notebook(
            id, null, Titles.forCreation(title, Titles.UNTITLED_NOTEBOOK), cover, p, false,
            SortKey.between(last, null), t, t, null, null, null,
        )
        insertNotebookRow(n)
        val page = Page(firstPageId ?: IdGenerator.make(), n.id, SortKey.between(null, null), p, createdAt = t, updatedAt = t)
        insertPageRow(page)
        n to page
    }
}

/** Whether a notebook, page or element of this library has `id`. */
@LibretaInternalApi
fun LibretaStore.idIsTaken(id: String): Boolean = db.scalarInt(
    "SELECT (SELECT COUNT(*) FROM notebooks WHERE id = ?1) + (SELECT COUNT(*) FROM pages WHERE id = ?1)\n" +
        "     + (SELECT COUNT(*) FROM elements WHERE id = ?1)",
    id,
) > 0

/**
 * Deletes pages at once (rows, elements, search rows; unreferenced assets are collected), live or trashed, with no
 * trash step and no operation-log entry. Refuses to remove every live page of a notebook (use [purgeNotebook]).
 * Unknown ids are `not_found`.
 */
@LibretaInternalApi
fun LibretaStore.purgePages(ids: List<String>) {
    write {
        val byNotebook = LinkedHashMap<String, MutableSet<String>>()
        for (id in ids) {
            val p = requirePage(id)
            byNotebook.getOrPut(p.notebookId) { HashSet() }.add(id)
        }
        for ((nb, set) in byNotebook) {
            val live = db.query("SELECT id FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", nb).mapNotNull { it.string("id") }
            if (live.isNotEmpty() && live.all { it in set }) {
                throw LibretaException(LibretaErrorCode.INVALID, "Una libreta necesita al menos una página", "Para borrarla entera usá purgeNotebook")
            }
        }
        for (id in ids.toSortedSet()) db.run("DELETE FROM pages WHERE id = ?", id)
        for (nb in byNotebook.keys.sorted()) touch(nb)
    }
    collectGarbage()
}

/** Deletes a notebook at once (live or trashed) with its pages, elements, search rows and log; no trash step. */
@LibretaInternalApi
fun LibretaStore.purgeNotebook(id: String) {
    write {
        requireNotebook(id)
        db.run("DELETE FROM notebooks WHERE id = ?", id)
    }
    collectGarbage()
}
