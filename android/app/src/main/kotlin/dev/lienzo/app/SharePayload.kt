package dev.lienzo.app

import dev.lienzo.core.URLTools
import dev.lienzo.core.YouTube

/**
 * What another app shared with "Guardar en Lienzo", classified into the card it becomes. Pure (no Android
 * types) so the rules are unit-tested on the JVM; [ShareActivity] builds it from the `ACTION_SEND` intent.
 * Share sheet only: "Pegar" keeps every pasted line ([PasteContent]).
 */
sealed class SharePayload {
    /** A web page (Chrome shares the URL as `EXTRA_TEXT` and the page title as `EXTRA_SUBJECT`). */
    data class Link(val url: String, val title: String?, val note: String?) : SharePayload()

    /** A YouTube URL (from the YouTube app or a browser): becomes a video card. */
    data class Video(val url: String, val videoId: String, val title: String?, val note: String?) : SharePayload()

    /** Plain text without a URL: a note card. */
    data class Text(val text: String) : SharePayload()

    /** One or more images (`EXTRA_STREAM`), kept as opaque URI strings. */
    data class Images(val uris: List<String>, val caption: String?) : SharePayload()

    companion object {
        private val urlPattern = Regex("""https?://[^\s<>"'«»“”]+""", RegexOption.IGNORE_CASE)
        private val trailing = charArrayOf('.', ',', ';', ':', '!', '?', ')', ']', '}', '…')

        /** YouTube's share subject: `Watch "Title" on YouTube` (and its translations with quotes). */
        private val youTubeSubject = Regex("""^[^"“«]*["“«](.+)["”»][^"”»]*YouTube\s*$""")

        /**
         * Classifies a share. `text`/`subject` are `EXTRA_TEXT`/`EXTRA_SUBJECT`; `streams` the image URIs.
         * Returns null when there is nothing to save.
         */
        fun from(text: String?, subject: String?, streams: List<String>, mimeType: String?): SharePayload? {
            val cleanText = text?.trim()?.ifEmpty { null }
            val cleanSubject = subject?.trim()?.ifEmpty { null }
            if (streams.isNotEmpty() && (mimeType == null || mimeType.startsWith("image/") || mimeType == "*/*")) {
                return Images(streams, cleanText ?: cleanSubject)
            }
            if (cleanText == null) return cleanSubject?.let { Text(it) }
            val url = firstUrl(cleanText)
            if (url == null) {
                val body = if (cleanSubject != null && !cleanText.contains(cleanSubject)) "$cleanSubject\n\n$cleanText" else cleanText
                return Text(body)
            }
            val normalized = URLTools.normalize(url) ?: return Text(cleanText)
            val rest = cleanText.replace(url, "").trim { it.isWhitespace() || it in "-–—|:.,;" }.ifEmpty { null }
            val videoId = YouTube.videoId(normalized)
            if (videoId != null) {
                val title = cleanSubject?.let { s -> youTubeSubject.find(s)?.groupValues?.get(1)?.trim() ?: s }
                    ?.takeUnless { it == url || it == normalized }
                    ?: rest?.takeIf { !it.contains('\n') && it.length <= 200 }
                return Video(normalized, videoId, title, rest?.takeUnless { it == title })
            }
            val title = cleanSubject?.takeUnless { it == url || it == normalized }
                ?: rest?.takeIf { !it.contains('\n') && it.length <= 200 }
            val note = rest?.takeUnless { it == title }
            return Link(normalized, title, note)
        }

        /** First http(s) URL in `text`, without trailing punctuation. */
        fun firstUrl(text: String): String? {
            val m = urlPattern.find(text) ?: return null
            var url = m.value
            while (url.isNotEmpty() && url.last() in trailing) {
                // Keep a closing parenthesis that belongs to the URL (Wikipedia-style).
                if (url.last() == ')' && url.count { it == '(' } >= url.count { it == ')' }) break
                url = url.dropLast(1)
            }
            return url.ifEmpty { null }
        }
    }
}
