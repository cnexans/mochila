package dev.lienzo.app

import dev.lienzo.core.DeepLink
import dev.lienzo.core.ItemKind
import dev.lienzo.core.URLTools
import dev.lienzo.core.YouTube

/** A card "Pegar" creates. */
sealed class PasteEntry {
    /** A web URL: a link card, or a video card for YouTube URLs. */
    data class Link(val url: String) : PasteEntry()

    /** A `lienzo://b/<board>[#<item>]` deep link: a reference card. */
    data class Ref(val boardId: String, val itemId: String?) : PasteEntry()

    /** Any other text: one note with all of it. */
    data class Note(val text: String) : PasteEntry()

    /** Kind of the card this entry becomes (its default width places the cards). */
    val kind: ItemKind
        get() = when (this) {
            is Link -> if (YouTube.videoId(url) != null) ItemKind.VIDEO else ItemKind.LINK
            is Ref -> ItemKind.REF
            is Note -> ItemKind.NOTE
        }
}

/** What the clipboard holds for "Pegar". */
sealed class ClipboardContent {
    data class Text(val text: String) : ClipboardContent()

    /** Images copied in another app ("Copiar imagen" in Chrome, a copied screenshot), as content URI strings. */
    data class Images(val uris: List<String>) : ClipboardContent()
}

/**
 * "Pegar" follows the Mac and iPad paste rules (`InsertPayload.classify`, App/Shared/Support/InsertPayload.swift),
 * not the share sheet's: pasted text never loses a line. Pure (no Android types), so the rules are unit-tested on
 * the JVM; [MainActivity] reads the clipboard into a [ClipboardContent].
 */
object PasteContent {
    /** Cards created next to each other before starting a new row (the Mac's `insertRowLength`). */
    const val ROW_LENGTH = 4

    /**
     * One link, video or reference card per line when every non-empty line is a web URL or a `lienzo://` deep
     * link; otherwise one note with the whole text. Empty for blank text.
     */
    fun classify(raw: String): List<PasteEntry> {
        val trimmed = raw.replace("\r\n", "\n").trim()
        if (trimmed.isEmpty()) return emptyList()
        val lines = trimmed.split('\n').map { it.trim() }.filter { it.isNotEmpty() }
        if (lines.isNotEmpty() && lines.all(::isLink)) return lines.map(::linkEntry)
        return listOf(PasteEntry.Note(trimmed))
    }

    /** True for `lienzo://` deep links and web URLs (with or without scheme). */
    fun isLink(line: String): Boolean = DeepLink.parse(line) != null || URLTools.looksLikeURL(line)

    private fun linkEntry(line: String): PasteEntry {
        DeepLink.parse(line)?.let { return PasteEntry.Ref(it.boardId, it.itemId) }
        return URLTools.normalize(line)?.let { PasteEntry.Link(it) } ?: PasteEntry.Note(line)
    }

    /**
     * The clipboard's content from its items: copied images (the items whose URI is an image) win unless there is
     * real text (the Mac rule: "image unless there is real text"). Null when there is nothing to paste.
     */
    fun fromClipboard(texts: List<String>, imageUris: List<String>): ClipboardContent? {
        val text = texts.filter { it.isNotBlank() }.joinToString("\n")
        if (text.isNotBlank()) return ClipboardContent.Text(text)
        if (imageUris.isNotEmpty()) return ClipboardContent.Images(imageUris)
        return null
    }

    /** Lower-case Spanish intent of the batch that pastes several cards ("pegar 3 enlaces"). */
    fun intent(entries: List<PasteEntry>): String {
        val n = entries.size
        val kinds = entries.map { it.kind }.toSet()
        val noun = when (kinds.singleOrNull()) {
            ItemKind.LINK -> if (n == 1) "enlace" else "enlaces"
            ItemKind.VIDEO -> if (n == 1) "video" else "videos"
            ItemKind.REF -> if (n == 1) "referencia" else "referencias"
            ItemKind.NOTE -> if (n == 1) "nota" else "notas"
            else -> "tarjetas"
        }
        return if (n == 1) "pegar $noun" else "pegar $n $noun"
    }
}
