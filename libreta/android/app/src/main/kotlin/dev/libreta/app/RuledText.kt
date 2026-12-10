package dev.libreta.app

import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperLineRole
import dev.libreta.core.PaperSpec
import kotlin.math.abs
import kotlin.math.max

/**
 * Typed text on ruled paper (review round 6, the user's finding «text boxes on ruled paper do not sit on the lines»):
 * a new text box puts its first baseline on the rule of the line it was started in, as converted handwriting does
 * (`HandwritingLayout.snappedBaseline`), and a box whose first baseline sits on a rule keeps it there when its size or
 * font changes. Pure geometry from the core's paper layout; the platform measures the first baseline
 * (`TextBoxPainter.firstBaselineOffset`). Later lines keep the font's own line height.
 */
object RuledText {
    /** How far a baseline may be from a rule and still count as sitting on it (points). */
    const val ON_RULE_TOLERANCE = 0.5

    /** The rules of a ruled page (y in points, top to bottom); empty for every other template. */
    fun rules(paper: PaperSpec): List<Double> {
        if (PaperGeometry.ruleSpacing(paper.template) == null) return emptyList()
        return PaperGeometry.layout(paper).lines.filter { it.role == PaperLineRole.RULE }.map { it.from.y }.sorted()
    }

    /**
     * The rule a text started at `y` writes on: the first rule at or below `y` (the line whose band, from the rule
     * above down to this one, holds `y`), when it is at most one rule spacing away; null on paper without rules, above
     * the first line's band (the header) and below the last rule.
     */
    fun lineRule(paper: PaperSpec, y: Double): Double? {
        val spacing = (PaperGeometry.ruleSpacing(paper.template) ?: return null) * PaperGeometry.POINTS_PER_MILLIMETER
        val rule = rules(paper).firstOrNull { it >= y } ?: return null
        return rule.takeIf { it - y <= spacing }
    }

    /**
     * Top of a new text box started at `at.y` whose first baseline is `firstBaselineOffset` below its top: on ruled
     * paper the baseline goes on [lineRule]; elsewhere (or off the lines) the box starts 10 pt above the point, as
     * before; also with `snap` off («Ajustar a los renglones», on by default). Always kept on the page (`boxHeight`
     * tall).
     */
    fun newBoxTop(paper: PaperSpec, y: Double, firstBaselineOffset: Double, boxHeight: Double, snap: Boolean = true): Double {
        val top = lineRule(paper, y)?.takeIf { snap }?.let { it - firstBaselineOffset } ?: (y - 10)
        return top.coerceIn(0.0, max(0.0, paper.height - boxHeight))
    }

    /** True when `baseline` sits on one of the page's rules. */
    fun onRule(paper: PaperSpec, baseline: Double): Boolean = rules(paper).any { abs(it - baseline) <= ON_RULE_TOLERANCE }

    /**
     * Top of a restyled box (size, font, mode): when its first baseline sat on a rule it stays on that rule (the box
     * moves by the change of the first-baseline offset); otherwise the top does not move.
     */
    fun restyledTop(paper: PaperSpec, top: Double, oldOffset: Double, newOffset: Double): Double {
        val baseline = top + oldOffset
        if (!onRule(paper, baseline)) return top
        return max(0.0, baseline - newOffset)
    }
}
