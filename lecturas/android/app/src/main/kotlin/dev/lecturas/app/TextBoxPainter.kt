package dev.lecturas.app

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import dev.libreta.core.RGBAColor
import dev.libreta.core.TextData
import dev.libreta.core.TextFont
import dev.libreta.core.TextMode
import kotlin.math.max

/**
 * Text boxes of the notes sheets (Libreta's text elements), drawn as plain wrapped text in the box's font: Caveat
 * («Manuscrita»), STIX Two Text (serif) or Inter. Libreta draws Markdown and math; Lecturas' «Texto» tool writes
 * plain text, and Markdown from other sources shows as its plain text (`TextData.searchText`).
 */
object TextBoxPainter {
    /** Layout in a 4× space so small sizes keep their metrics. */
    private const val K = 4f

    fun typeface(font: TextFont): Typeface = when (font.raw) {
        "hand" -> Fonts.hand
        "serif" -> Fonts.serif(400)
        "mono" -> Typeface.MONOSPACE
        else -> Fonts.sans(400)
    }

    fun draw(canvas: Canvas, data: TextData) {
        val f = data.frame
        if (f.w <= 0 || data.size <= 0) return
        val text = if (data.mode == TextMode.PLAIN) data.markdown else data.searchText
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG)
        paint.textSize = (data.size * K).toFloat()
        paint.color = argb(data.color)
        paint.typeface = typeface(data.font)
        val width = max(1, (f.w * K).toInt())
        val align = when (data.align.raw) {
            "center" -> Layout.Alignment.ALIGN_CENTER
            "right" -> Layout.Alignment.ALIGN_OPPOSITE
            else -> Layout.Alignment.ALIGN_NORMAL
        }
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width).setAlignment(align).setIncludePad(false).build()
        canvas.save()
        canvas.translate(f.x.toFloat(), f.y.toFloat())
        canvas.scale(1 / K, 1 / K)
        layout.draw(canvas)
        canvas.restore()
    }

    fun drawLabel(canvas: Canvas, text: String, frame: dev.libreta.core.Rect, size: Double, color: RGBAColor, weight: Int) {
        if (frame.w <= 0 || size <= 0) return
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG)
        paint.textSize = (size * K).toFloat()
        paint.color = argb(color)
        paint.typeface = Fonts.sans(if (weight >= 600) 600 else 400)
        val width = max(1, (frame.w * K).toInt())
        val lineHeight = paint.fontMetrics.let { it.descent - it.ascent }
        val maxLines = max(1, ((frame.h + size * 0.3) * K / lineHeight).toInt())
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width)
            .setAlignment(Layout.Alignment.ALIGN_CENTER).setIncludePad(false).setMaxLines(maxLines)
            .setEllipsize(TextUtils.TruncateAt.END).build()
        canvas.save()
        canvas.translate(frame.x.toFloat(), frame.y.toFloat())
        canvas.scale(1 / K, 1 / K)
        layout.draw(canvas)
        canvas.restore()
    }

    fun argb(hex: String): Int = argb(RGBAColor.parse(hex) ?: RGBAColor.black)

    fun argb(c: RGBAColor): Int = (c.a shl 24) or (c.r shl 16) or (c.g shl 8) or c.b
}
