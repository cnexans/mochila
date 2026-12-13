package dev.lecturas.app

import java.io.File
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Synthetic EPUBs written by the tests themselves (never a user's book): a title, a stylesheet and spine items given
 * as XHTML bodies. `toc` names the items in the nav (all of them by default).
 */
object TestEpubs {
    class Doc(val name: String, val title: String, val body: String)

    fun write(out: File, title: String, docs: List<Doc>, css: String = "", id: String = "prueba-" + title.hashCode(), images: Map<String, ByteArray> = emptyMap(), nav: Boolean = true) {
        out.parentFile?.mkdirs()
        ZipOutputStream(out.outputStream()).use { z ->
            fun put(name: String, text: String, stored: Boolean = false) {
                val bytes = text.toByteArray()
                val e = ZipEntry(name)
                if (stored) {
                    e.method = ZipEntry.STORED
                    e.size = bytes.size.toLong()
                    e.crc = CRC32().apply { update(bytes) }.value
                }
                z.putNextEntry(e); z.write(bytes); z.closeEntry()
            }
            put("mimetype", "application/epub+zip", stored = true)
            put("META-INF/container.xml", """<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
            val manifest = docs.joinToString("") { """<item id="${it.name}" href="${it.name}.xhtml" media-type="application/xhtml+xml"/>""" } +
                images.keys.joinToString("") { n -> """<item id="img-${n.substringBefore('.')}" href="Images/$n" media-type="image/png"/>""" }
            val spine = docs.joinToString("") { """<itemref idref="${it.name}"/>""" }
            put("OEBPS/content.opf", """<?xml version="1.0" encoding="UTF-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">$id</dc:identifier><dc:title>$title</dc:title><dc:language>es</dc:language></metadata><manifest>$manifest<item id="css" href="style.css" media-type="text/css"/>${if (nav) """<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>""" else ""}</manifest><spine>$spine</spine></package>""")
            val toc = docs.joinToString("") { """<li><a href="${it.name}.xhtml">${it.title}</a></li>""" }
            put("OEBPS/nav.xhtml", """<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Índice</title></head><body><nav epub:type="toc"><ol>$toc</ol></nav></body></html>""")
            put("OEBPS/style.css", css)
            for ((n, bytes) in images) {
                val e = ZipEntry("OEBPS/Images/$n")
                z.putNextEntry(e); z.write(bytes); z.closeEntry()
            }
            for (d in docs) {
                put("OEBPS/${d.name}.xhtml", """<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>${d.title}</title><link href="style.css" rel="stylesheet" type="text/css"/></head><body>${d.body}</body></html>""")
            }
        }
    }

    /** A PNG of `w` × `h` px in one colour (a figure). */
    fun png(w: Int, h: Int, color: Int = 0xFF5A7AB0.toInt()): ByteArray = java.io.ByteArrayOutputStream().also { o ->
        android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
            .compress(android.graphics.Bitmap.CompressFormat.PNG, 100, o)
    }.toByteArray()

    /**
     * A chapter like O'Reilly's (review round 3, «Software Architecture: The Hard Parts», ch. 4): a wrapping div and
     * section, paragraphs, and `figures` figures (an image, a caption «Figure 4-n.») every few paragraphs; `late` = an
     * empty `<div id="late">` early on, where a test can add a late-arriving image.
     */
    fun figureChapter(figures: Int, image: (Int) -> String = { "fig${it % 3}.png" }): String = buildString {
        append("<div id=\"sbo-rt-content\"><section data-type=\"chapter\"><div class=\"chapter\"><h1><span class=\"label\">Chapter 4. </span>Architectural Decomposition</h1>")
        append("<div id=\"late\"></div>")
        for (f in 1..figures) {
            for (k in 1..3) append("<p>Paragraph $f.$k. However, another way to think of isolating one part of a system is to tease apart the coupling that keeps the pieces of an application together, as illustrated in the figure below and described in the text that follows it.</p>")
            append("<figure><div class=\"figure\" id=\"fig-$f\"><img src=\"Images/${image(f)}\" alt=\"Figura $f\"/><h6><span class=\"label\">Figure 4-$f. </span>Extracting a part of a system $f</h6></div></figure>")
        }
        append("<p>The end of the chapter.</p></div></section></div>")
    }

    /** `n` paragraphs of plain Spanish prose (a chapter several screen pages long). */
    fun prose(n: Int, tag: String = "p"): String = (1..n).joinToString("") { i ->
        "<$tag>Párrafo $i. Había una vez un lector que pasaba las páginas con el dedo, despacio, mirando cómo la hoja " +
            "seguía su mano y se acomodaba sola al soltarla, como en los libros de papel que tanto le gustaban.</$tag>"
    }

    /**
     * A copyright page like O'Reilly's (review round 2, «Building Microservices»): a CSS reset, a staff table of
     * paragraphs in cells, lists, and the legal text after the table, ending with `end`.
     */
    fun copyrightPage(end: String): String = buildString {
        append("<section data-type=\"copyright-page\"><div class=\"preface\"><h1>Un libro de prueba</h1>")
        append("<p class=\"author\">por <span>Ana</span> <span>Autora</span></p><p>Copyright © 2021. Todos los derechos reservados.</p>")
        append("<p>Publicado por Editorial de Prueba, Calle Falsa 123.</p><p>").append("Los libros pueden comprarse para uso educativo. ".repeat(4)).append("</p>")
        append("<table class=\"staff\"><tbody>")
        for (r in 1..5) append("<tr><td><p><span>Rol $r:</span> Persona $r</p></td><td><p><span>Otro rol $r:</span> Alguien $r</p></td></tr>")
        append("<tr><td><p><span>Corrector:</span> Carlos Corrector</p></td></tr></tbody></table>")
        append("<ul class=\"printings\"><li><span>Febrero 2015:</span> Primera edición</li><li><span>Agosto 2021:</span> Segunda edición</li></ul>")
        append("<div><h1 class=\"revisions\">Historial de revisiones de la segunda edición</h1><ul><li><span>2021-07-23:</span> Primera publicación</li></ul></div>")
        append("<p>Ver la página de erratas para más detalles.</p><div class=\"legal\">")
        repeat(4) { append("<p>").append("El editor y el autor hicieron todo lo posible para que la información sea exacta, pero no se hacen responsables de errores u omisiones. ".repeat(3)).append("</p>") }
        append("</div><p>$end</p></div></section>")
    }

    /** The CSS reset of those books (tables collapsed, margins zeroed). */
    const val RESET_CSS = "html,body,div,span,h1,p,ul,li,table,tbody,tr,td,section{margin:0;padding:0;border:0;font-size:100%;vertical-align:baseline}" +
        "table{border-collapse:collapse;border-spacing:0}section[data-type=\"copyright-page\"] h1{font-size:1.4em}"
}
