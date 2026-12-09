package dev.libreta.app

import android.content.Context
import android.graphics.Typeface
import android.graphics.fonts.FontVariationAxis
import dev.libreta.core.TextFont

/**
 * The four text-box fonts (docs/SPEC.md "Text"): system (Roboto), Source Serif 4, JetBrains Mono and Caveat
 * («Manuscrita»), bundled from `shared/fonts` (OFL-1.1). Variable fonts get their weight through the `wght` axis.
 */
object Fonts {
    private lateinit var appContext: Context
    private val cache = HashMap<String, Typeface>()

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    private fun file(font: TextFont, italic: Boolean): String? = when (font) {
        TextFont.SYSTEM -> null
        TextFont.SERIF -> if (italic) "SourceSerif4-Italic-Variable.ttf" else "SourceSerif4-Variable.ttf"
        TextFont.MONO -> if (italic) "JetBrainsMono-Italic-Variable.ttf" else "JetBrainsMono-Variable.ttf"
        TextFont.HAND -> "Caveat-Variable.ttf"
    }

    fun typeface(font: TextFont, bold: Boolean = false, italic: Boolean = false): Typeface {
        val key = "${font.raw}|$bold|$italic"
        synchronized(cache) { cache[key]?.let { return it } }
        val weight = if (bold) 700 else 400
        val name = file(font, italic)
        val tf = if (name == null || !::appContext.isInitialized) {
            Typeface.create(Typeface.DEFAULT, weight, italic)
        } else {
            runCatching {
                Typeface.Builder(appContext.assets, "fonts/$name")
                    .setFontVariationSettings(arrayOf(FontVariationAxis("wght", weight.toFloat())))
                    .setWeight(weight)
                    .setItalic(italic)
                    .build()
            }.getOrNull() ?: Typeface.create(Typeface.DEFAULT, weight, italic)
        }
        synchronized(cache) { cache[key] = tf }
        return tf
    }
}
