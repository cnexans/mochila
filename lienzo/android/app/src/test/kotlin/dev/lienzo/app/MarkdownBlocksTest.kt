package dev.lienzo.app

import dev.lienzo.app.MarkdownBlocks.Block
import dev.lienzo.app.MarkdownBlocks.SpanKind
import org.junit.Assert.assertEquals
import org.junit.Test

class MarkdownBlocksTest {
    @Test
    fun parsesTheNoteSubset() {
        val blocks = MarkdownBlocks.parse("# Objetivo\nBeta en marzo\ncon 30 usuarios\n\n- [x] Landing\n- [ ] Invitaciones\n- punto\n1. uno\n> cita\n---\n```\ncode\n```")
        assertEquals(
            listOf(
                Block.Heading(0, 1, "Objetivo"),
                Block.Paragraph(1, "Beta en marzo\ncon 30 usuarios"),
                Block.Task(4, true, "Landing", 0),
                Block.Task(5, false, "Invitaciones", 0),
                Block.Bullet(6, "punto", 0),
                Block.Numbered(7, "1", "uno", 0),
                Block.Quote(8, "cita"),
                Block.Rule(9),
                Block.Code(10, "code"),
            ),
            blocks,
        )
    }

    @Test
    fun togglesTheTaskOnItsSourceLine() {
        val text = "Lista\n- [ ] uno\n  - [x] dos"
        assertEquals("Lista\n- [x] uno\n  - [x] dos", MarkdownBlocks.toggleTask(text, 1))
        assertEquals("Lista\n- [ ] uno\n  - [ ] dos", MarkdownBlocks.toggleTask(text, 2))
        assertEquals(text, MarkdownBlocks.toggleTask(text, 0))
        assertEquals(1 to 2, MarkdownBlocks.taskProgress(text))
    }

    @Test
    fun inlineSpans() {
        val i = MarkdownBlocks.inline("Ver **[[Roadmap|el plan]]** y *ya* `x` [web](https://a.com) ~~no~~")
        assertEquals("Ver el plan y ya x web no", i.text)
        assertEquals(
            listOf(
                MarkdownBlocks.Span(SpanKind.BOLD, 4, 11),
                MarkdownBlocks.Span(SpanKind.WIKI, 4, 11, "Roadmap"),
                MarkdownBlocks.Span(SpanKind.ITALIC, 14, 16),
                MarkdownBlocks.Span(SpanKind.CODE, 17, 18),
                MarkdownBlocks.Span(SpanKind.LINK, 19, 22, "https://a.com"),
                MarkdownBlocks.Span(SpanKind.STRIKE, 23, 25),
            ),
            i.spans,
        )
    }

    @Test
    fun bareUrlsAndDeepLinksAreLinks() {
        val i = MarkdownBlocks.inline("ir a lienzo://b/abcdefghij#x y https://e.com/p.")
        assertEquals(listOf("lienzo://b/abcdefghij#x", "https://e.com/p"), i.spans.map { it.target })
    }

    @Test
    fun snakeCaseIsNotItalic() {
        assertEquals(emptyList<MarkdownBlocks.Span>(), MarkdownBlocks.inline("mi_variable_larga").spans)
    }
}
