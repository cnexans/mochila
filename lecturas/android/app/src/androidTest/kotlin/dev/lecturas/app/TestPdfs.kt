package dev.lecturas.app

import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import java.io.File

/** Synthetic PDFs written by the tests themselves (never a user's book): `pages` A5 pages with «Página n» and prose. */
object TestPdfs {
    fun write(out: File, pages: Int, line: (Int) -> String = { "Página $it de la prueba" }) {
        out.parentFile?.mkdirs()
        val doc = PdfDocument()
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 14f }
        for (i in 1..pages) {
            val page = doc.startPage(PdfDocument.PageInfo.Builder(420, 595, i).create())
            page.canvas.drawText(line(i), 40f, 60f, paint)
            for (k in 0 until 20) page.canvas.drawText("Línea $k de la página $i, texto de relleno.", 40f, 100f + k * 20f, paint)
            doc.finishPage(page)
        }
        out.outputStream().use { doc.writeTo(it) }
        doc.close()
    }
}
