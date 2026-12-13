package dev.lecturas.app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OfflineRecognitionTest {
    @Test fun readImageOnlyPage() {
        val file = File.createTempFile("scan", ".pdf", InstrumentationRegistry.getInstrumentation().targetContext.cacheDir)
        try {
            val doc = PdfDocument()
            try {
                val page = doc.startPage(PdfDocument.PageInfo.Builder(640, 800, 1).create())
                val bitmap = Bitmap.createBitmap(640, 800, Bitmap.Config.ARGB_8888)
                Canvas(bitmap).apply {
                    drawColor(Color.WHITE)
                    drawText("Matrices y vectores", 40f, 140f, Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 48f })
                }
                page.canvas.drawBitmap(bitmap, 0f, 0f, null)
                doc.finishPage(page)
                file.outputStream().use { doc.writeTo(it) }
            } finally { doc.close() }
            val text = AndroidImages.recognize(file, 0)
            assertTrue(text, text.contains("matrices", ignoreCase = true))
        } finally { file.delete() }
    }
}
