import CoreGraphics
import CoreText
import Foundation
import LibretaCore

/// Text boxes and labels drawn with CoreText: the apps' copy of the CLI's drawer
/// (`Sources/libreta/Render/CoreTextBoxDrawer.swift`; keep the two in step) plus `fittedHeight`, used by the editor to
/// size text boxes. Text drawn into a PDF context stays selectable (CoreText embeds the fonts with their ToUnicode
/// maps). The apps register the bundled fonts (`FontRegistry`) before the first text is drawn.
///
/// Markdown (the subset of docs/SPEC.md): headings, bold, italic, strike, inline code and fenced code blocks, bullet,
/// ordered and task lists (nested by their indentation, the hang as wide as the widest number), quotes (with a bar),
/// tables (columns on tab stops as wide as their widest cell, the header bold over a rule), links (their text in the
/// accent color, underlined), thematic breaks (a hairline across the box). Formulas are drawn from the element's
/// `math` cache as vector paths (`MathSVG.items`), inline ones on the baseline, display ones centered on their own
/// line; a formula missing from the cache (a TeX error) is written as its source in red followed by MathJax's message.
struct CoreTextBoxDrawer: TextBoxDrawing {
    static let mathKey = NSAttributedString.Key("dev.libreta.math")
    /// Lines drawn after the text (`Rule`): CoreText has no borders.
    static let ruleKey = NSAttributedString.Key("dev.libreta.rule")

    /// A line drawn with a paragraph: under a table's header row, through a thematic break, beside a quote.
    /// x in points from the box's left edge.
    final class Rule: NSObject {
        enum Kind { case underline, middle, bar }
        let kind: Kind
        let x0: Double
        let x1: Double
        init(_ kind: Kind, x0: Double, x1: Double) { self.kind = kind; self.x0 = x0; self.x1 = x1 }
    }
    /// `~~strike~~` runs: CoreText has no strikethrough attribute, so the line is stroked after the text
    /// (`drawStrikes`), as Android's `StrikethroughSpan` does.
    static let strikeKey = NSAttributedString.Key("dev.libreta.strike")

    func draw(_ item: TextBoxItem, in ctx: CGContext, renderer: CGDisplayListRenderer) {
        let data = item.data
        guard data.frame.w > 0 else { return }
        let built = data.mode == .plain ? Self.plain(data) : Self.markdown(data)
        let framesetter = CTFramesetterCreateWithAttributedString(built.text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: data.frame.w, height: .greatestFiniteMagnitude), nil)
        let height = max(data.frame.h, ceil(fit.height) + 2)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: data.frame.w, height: height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        ctx.saveGState()
        ctx.translateBy(x: data.frame.x, y: data.frame.y + height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        // Line by line; the placeholder runs of formulas (U+FFFC) are not drawn, so a PDF's text layer carries the
        // words only (copying text from an exported PDF never pastes object-replacement characters).
        let length = built.text.length
        let chars = built.text.string as NSString
        for (line, origin) in zip(lines, origins) {
            let range = CTLineGetStringRange(line)
            let end = range.location + range.length
            Self.drawRules(line, origin: origin, paragraphEnd: end >= length || (end > 0 && chars.character(at: end - 1) == 0x0A),
                           width: data.frame.w, in: ctx)
            ctx.textPosition = origin
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            if runs.allSatisfy({ (CTRunGetAttributes($0) as NSDictionary)[Self.mathKey] == nil }) {
                CTLineDraw(line, ctx)
            } else {
                for run in runs where (CTRunGetAttributes(run) as NSDictionary)[Self.mathKey] == nil {
                    CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                }
            }
            Self.drawStrikes(line, origin: origin, in: ctx)
        }
        ctx.restoreGState()
        // Formulas: placed where CoreText left room for them (run delegates).
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                guard let index = attrs[Self.mathKey] as? Int, index < built.math.count else { continue }
                let math = built.math[index]
                let range = CTRunGetStringRange(run)
                let x = CTLineGetOffsetForStringIndex(line, range.location, nil)
                let baseline = data.frame.y + height - origin.y
                let top = Point(data.frame.x + origin.x + x, baseline - math.height)
                renderer.draw(MathSVG.items(math, origin: top, color: built.color), in: ctx)
            }
        }
    }

    /// A strike line in text space (y up).
    struct StrikeSegment {
        var y: CGFloat
        var x0: CGFloat
        var x1: CGFloat
        var thickness: CGFloat
        var color: CGColor
    }

    /// Strikes through the `strikeKey` runs of a laid-out line (text space: y up, `origin` = the line's baseline).
    static func drawStrikes(_ line: CTLine, origin: CGPoint, in ctx: CGContext) {
        for seg in strikeSegments(line, origin: origin) {
            ctx.saveGState()
            ctx.setStrokeColor(seg.color)
            ctx.setLineWidth(seg.thickness)
            ctx.setLineCap(.butt)
            ctx.move(to: CGPoint(x: seg.x0, y: seg.y))
            ctx.addLine(to: CGPoint(x: seg.x1, y: seg.y))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// The `Rule`s of a laid-out line (text space: y up, `origin` = the line's baseline): a table header's rule under
    /// its last line, a thematic break's hairline across the box, a quote's bar beside every line.
    static func drawRules(_ line: CTLine, origin: CGPoint, paragraphEnd: Bool, width: Double, in ctx: CGContext) {
        guard let (rule, color, size) = rule(of: line) else { return }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        ctx.saveGState()
        ctx.setLineCap(.butt)
        switch rule.kind {
        case .underline:
            guard paragraphEnd else { ctx.restoreGState(); return }
            ctx.setStrokeColor(color.copy(alpha: color.alpha * 0.55) ?? color)
            ctx.setLineWidth(max(0.6, size * 0.05))
            let y = origin.y - descent - max(1.5, size * 0.12)
            ctx.move(to: CGPoint(x: rule.x0, y: y))
            ctx.addLine(to: CGPoint(x: rule.x1, y: y))
        case .middle:
            ctx.setStrokeColor(color.copy(alpha: color.alpha * 0.4) ?? color)
            ctx.setLineWidth(max(0.6, size * 0.05))
            let y = origin.y + (ascent - descent) / 2
            ctx.move(to: CGPoint(x: rule.x0, y: y))
            ctx.addLine(to: CGPoint(x: min(rule.x1, width), y: y))
        case .bar:
            ctx.setStrokeColor(color.copy(alpha: color.alpha * 0.45) ?? color)
            ctx.setLineWidth(max(2, size * 0.16))
            ctx.move(to: CGPoint(x: rule.x0, y: origin.y - descent))
            ctx.addLine(to: CGPoint(x: rule.x0, y: origin.y + ascent))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// The rule a line carries (the first run with one), its run's color and font size.
    static func rule(of line: CTLine) -> (Rule, CGColor, CGFloat)? {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let rule = attrs[ruleKey] as? Rule else { continue }
            let color = attrs[kCTForegroundColorAttributeName as String] as! CGColor
            let font = attrs[kCTFontAttributeName as String] as! CTFont
            return (rule, color, CTFontGetSize(font))
        }
        return nil
    }

    /// The strike lines of a laid-out line: at half the run font's x-height above the baseline, the font's underline
    /// thickness (at least 5 % of its size), the run's color, across the run's typographic width.
    static func strikeSegments(_ line: CTLine, origin: CGPoint) -> [StrikeSegment] {
        var out: [StrikeSegment] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard attrs[strikeKey] != nil, attrs[mathKey] == nil, CTRunGetGlyphCount(run) > 0 else { continue }
            let font = attrs[kCTFontAttributeName as String] as! CTFont
            let color = attrs[kCTForegroundColorAttributeName as String] as! CGColor
            var first = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &first)
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            out.append(StrikeSegment(y: origin.y + CTFontGetXHeight(font) / 2, x0: origin.x + first.x,
                                     x1: origin.x + first.x + width,
                                     thickness: max(CTFontGetUnderlineThickness(font), CTFontGetSize(font) * 0.05), color: color))
        }
        return out
    }

    /// Height the text of `data` needs at its frame width (what `draw` uses when it exceeds `frame.h`).
    static func fittedHeight(_ data: TextData) -> Double {
        guard data.frame.w > 0 else { return data.size * 1.4 }
        let built = data.mode == .plain ? plain(data) : markdown(data)
        guard built.text.length > 0 else { return ceil(data.size * 1.3) + 2 }
        let framesetter = CTFramesetterCreateWithAttributedString(built.text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: data.frame.w, height: .greatestFiniteMagnitude), nil)
        return ceil(fit.height) + 2
    }

    /// Distance from the top of the box to its first baseline (to line typed text up with handwriting).
    static func firstBaselineOffset(_ data: TextData) -> Double {
        var probe = data
        if probe.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { probe.markdown = "x" }
        let built = probe.mode == .plain ? plain(probe) : markdown(probe)
        let framesetter = CTFramesetterCreateWithAttributedString(built.text)
        let height = max(probe.frame.h, fittedHeight(probe), probe.size * 2)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: max(probe.frame.w, 1), height: height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        guard !lines.isEmpty else { return probe.size * 0.95 }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 1), &origin)
        return height - origin.y
    }

    /// Laid-out characters of a text box (page points), for the handwriting gestures over typed text. Only when the
    /// drawn text is the source itself («Texto simple», or Markdown without markup); nil otherwise.
    static func characterBoxes(_ data: TextData) -> [HandwritingLayout.CharBox]? {
        guard data.frame.w > 0 else { return nil }
        let built = data.mode == .plain ? plain(data) : markdown(data)
        guard built.text.string == data.markdown else { return nil }
        let framesetter = CTFramesetterCreateWithAttributedString(built.text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: data.frame.w, height: .greatestFiniteMagnitude), nil)
        let height = max(data.frame.h, ceil(fit.height) + 2)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: data.frame.w, height: height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let ns = built.text.string as NSString
        var out: [HandwritingLayout.CharBox] = []
        for (line, origin) in zip(lines, origins) {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let baseline = data.frame.y + height - origin.y
            let range = CTLineGetStringRange(line)
            var i = range.location
            while i < range.location + range.length {
                let r = ns.rangeOfComposedCharacterSequence(at: i)
                let s = ns.substring(with: r)
                if s != "\n" {
                    let x0 = CTLineGetOffsetForStringIndex(line, r.location, nil)
                    let x1 = CTLineGetOffsetForStringIndex(line, NSMaxRange(r), nil)
                    out.append(HandwritingLayout.CharBox(
                        range: r,
                        rect: Rect(x: data.frame.x + origin.x + min(x0, x1), y: baseline - ascent, w: abs(x1 - x0), h: ascent + descent),
                        isSpace: s.trimmingCharacters(in: .whitespaces).isEmpty))
                }
                i = NSMaxRange(r)
            }
        }
        return out
    }

    /// Width of the widest line of `text` set in `data`'s font and size (no wrapping).
    static func naturalWidth(_ text: String, like data: TextData) -> Double {
        var probe = data
        probe.markdown = text
        let built = probe.mode == .plain ? plain(probe) : markdown(probe)
        let framesetter = CTFramesetterCreateWithAttributedString(built.text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: CGFloat(100_000), height: CGFloat.greatestFiniteMagnitude), nil)
        return ceil(fit.width)
    }

    func drawLabel(_ text: String, frame: Rect, size: Double, color: RGBAColor, weight: Int, in ctx: CGContext) {
        let font = Self.font(.system, size: size, bold: weight >= 600, italic: false)
        let para = Self.paragraph(alignment: .left, lineBreak: .byWordWrapping)
        let s = NSAttributedString(string: text.precomposedStringWithCanonicalMapping, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGDisplayListRenderer.cgColor(color),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): para,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(s)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: frame.w, height: frame.h + size * 0.3), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.saveGState()
        ctx.translateBy(x: frame.x, y: frame.y + frame.h + size * 0.3)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        let lines = CTFrameGetLines(ctFrame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(ctFrame, CFRange(location: 0, length: 0), &origins)
        let visible = CTFrameGetVisibleStringRange(ctFrame)
        for (i, line) in lines.enumerated() {
            var drawn = line
            // Ellipsize the last line when the text goes on.
            if i == lines.count - 1, visible.location + visible.length < s.length {
                let range = CTLineGetStringRange(line)
                let rest = s.attributedSubstring(from: NSRange(location: range.location, length: s.length - range.location))
                let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: s.attributes(at: 0, effectiveRange: nil)))
                if let t = CTLineCreateTruncatedLine(CTLineCreateWithAttributedString(rest), frame.w, .end, token) { drawn = t }
            }
            let width = CTLineGetTypographicBounds(drawn, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(drawn)
            ctx.textPosition = CGPoint(x: max(0, (frame.w - width) / 2), y: origins[i].y)
            CTLineDraw(drawn, ctx)
        }
        ctx.restoreGState()
    }

    // MARK: Building the attributed text

    struct Built {
        var text: NSAttributedString
        var math: [MathCache]
        var color: RGBAColor
    }

    struct Style {
        var font: TextFont
        var size: Double
        /// Bold / italic of the block (a heading is bold, a quote italic).
        var bold = false
        var italic = false
        /// Inline `**strong**` and `*emphasis*`, nested flags of their own: the font is bold when the block or the
        /// inline markup says so (a `**` inside a heading never turns the heading's weight off).
        var strong = false
        var emphasis = false
        var mono = false
        var strike = false
        var color: RGBAColor
        var alignment: CTTextAlignment
        var indent: Double = 0
        /// Width of a list bullet hanging left of `indent` on the first line.
        var hang: Double = 0
        /// Link text: the accent color, underlined.
        var link = false
        /// Tab stops (table columns); nil = one at `indent` (the list bullet's).
        var tabs: [(location: Double, alignment: CTTextAlignment)]?
        var rule: Rule?
    }

    /// Seconds a box may spend asking MathJax for the messages of formulas that are not cached (memoized ones cost
    /// nothing), so a box full of broken formulas never stalls a render.
    static let errorLookupBudget = 0.25

    static func plain(_ data: TextData) -> Built {
        let color = RGBAColor(hex: data.color) ?? .black
        let style = Style(font: data.font, size: data.size, color: color, alignment: alignment(data.align))
        let out = NSMutableAttributedString(string: data.markdown, attributes: attributes(style))
        return Built(text: out, math: [], color: color)
    }

    static func markdown(_ data: TextData) -> Built {
        let color = RGBAColor(hex: data.color) ?? .black
        var math: [MathCache] = []
        let out = NSMutableAttributedString()
        let base = Style(font: data.font, size: data.size, color: color, alignment: alignment(data.align))
        let text = data.markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        // Display formulas become their own paragraphs (placeholder lines `\u{E002}<n>`).
        var displays: [MathSpan] = []
        var source = ""
        var cursor = text.utf16.startIndex
        for span in MathTypesetter.spans(in: text) where span.display {
            let start = text.utf16.index(text.utf16.startIndex, offsetBy: span.range.lowerBound)
            let end = text.utf16.index(text.utf16.startIndex, offsetBy: span.range.upperBound)
            source += String(text[cursor..<start]) + "\n\u{E002}\(displays.count)\n"
            displays.append(span)
            cursor = end
        }
        source += String(text[cursor...])

        // A formula missing from the cache is a TeX error (or one past the 500 a box caches, shown as TeX without a
        // message): its source in red, then MathJax's message in red, upright, with the TeX it quotes («\foo») in the
        // source's monospace (review round 5: in italics the backslash read as a bar, «|foo»).
        var distinct = Set<String>()
        var budget = errorLookupBudget
        func appendMath(_ tex: String, display: Bool, style: Style, into target: NSMutableAttributedString, record: Bool) {
            distinct.insert((display ? "D" : "I") + tex)
            guard let m = data.math.first(where: { $0.tex == tex && $0.display == display }) else {
                var err = style
                err.color = RGBAColor(hex: "#D0312D")!
                err.mono = true
                err.link = false
                err.strike = false
                target.append(NSAttributedString(string: display ? "$$\(tex)$$" : "$\(tex)$", attributes: attributes(err)))
                if distinct.count <= Limits.maxFormulasPerText,
                   let message = mathErrorMessage(tex: tex, display: display, size: data.size, budget: &budget) {
                    err.italic = false
                    err.emphasis = false
                    for (piece, tex) in errorMessageRuns(" (\(message))") {
                        err.mono = tex
                        target.append(NSAttributedString(string: piece, attributes: attributes(err)))
                    }
                }
                return
            }
            // The cache is typeset at the box's size: a formula in a heading (or a code block) follows its run's size.
            let sized = style.size == data.size ? m : (MathSVG.rescaled(m, fontSize: style.size) ?? m)
            let index = record ? math.count : -1
            if record { math.append(sized) }
            target.append(mathRun(sized, index: index, style: style))
        }
        func inline(_ text: String, _ style: Style, into target: NSMutableAttributedString, record: Bool = true) {
            appendInline(text, style: style, into: target) { appendMath($0, display: $1, style: $2, into: target, record: record) }
        }

        var first = true
        func newParagraph() {
            if !first { out.append(NSAttributedString(string: "\n", attributes: attributes(base))) }
            first = false
        }

        /// A table: every column as wide as its widest cell (plus a gap), its cells on tab stops; the header row
        /// (when a separator row follows it) bold over a rule; `:--:` / `--:` center or right-align a column.
        func appendTable(_ block: [String]) {
            var aligns: [CTTextAlignment] = []
            var rows: [[String]] = []
            var headerRows = 0
            for (k, t) in block.enumerated() {
                if isTableSeparator(t) {
                    if k == 1 { headerRows = 1 }
                    if aligns.isEmpty {
                        aligns = tableCells(t).map { c in
                            let l = c.hasPrefix(":"), r = c.hasSuffix(":")
                            return l && r ? .center : r ? .right : .left
                        }
                    }
                    continue
                }
                rows.append(tableCells(t))
            }
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return }
            var cellStyle = base
            cellStyle.alignment = .left
            var widths = [Double](repeating: 0, count: columns)
            for (r, row) in rows.enumerated() {
                var st = cellStyle
                st.bold = r < headerRows
                for (c, cell) in row.enumerated() {
                    let probe = NSMutableAttributedString()
                    inline(cell, st, into: probe, record: false)
                    widths[c] = max(widths[c], CTLineGetTypographicBounds(CTLineCreateWithAttributedString(probe), nil, nil, nil))
                }
            }
            let gap = max(base.size * 1.2, 10)
            var starts: [Double] = []
            var x = base.indent
            for w in widths { starts.append(x); x += w + gap }
            let right = x - gap
            var tabs: [(location: Double, alignment: CTTextAlignment)] = []
            for c in 1..<max(columns, 1) {
                let a = c < aligns.count ? aligns[c] : .left
                let loc = a == .center ? starts[c] + widths[c] / 2 : a == .right ? starts[c] + widths[c] : starts[c]
                tabs.append((loc, a))
            }
            cellStyle.tabs = tabs
            for (r, row) in rows.enumerated() {
                newParagraph()
                var st = cellStyle
                if r < headerRows {
                    st.bold = true
                    st.rule = Rule(.underline, x0: base.indent, x1: right)
                }
                for c in 0..<columns {
                    if c > 0 { out.append(NSAttributedString(string: "\t", attributes: attributes(st))) }
                    if c < row.count { inline(row[c], st, into: out) }
                }
            }
        }

        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let lists = scanLists(lines)
        // Hang (marker column) and content indent of each list level: bullets 1.4 em, numbers as wide as the widest
        // number of that level plus half an em.
        func hang(_ level: Int) -> Double {
            guard let digits = lists.digits[level] else { return base.size * 1.4 }
            let probe = NSAttributedString(string: String(repeating: "0", count: digits) + ".", attributes: attributes(base))
            return max(base.size * 1.4, CTLineGetTypographicBounds(CTLineCreateWithAttributedString(probe), nil, nil, nil) + base.size * 0.5)
        }
        func contentIndent(_ level: Int) -> Double { (0...level).reduce(0) { $0 + hang($1) } }

        var inFence = false
        var fence = ""
        var n = 0
        while n < lines.count {
            let index = n
            let line = lines[n]
            n += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                if !inFence { inFence = true; fence = marker; continue }
                if marker == fence { inFence = false; continue }
            }
            if inFence {
                newParagraph()
                var s = base
                s.mono = true
                s.size = base.size * 0.92
                s.alignment = .left
                out.append(NSAttributedString(string: line.precomposedStringWithCanonicalMapping, attributes: attributes(s)))
                continue
            }
            if trimmed.hasPrefix("\u{E002}"), let k = Int(trimmed.dropFirst()), k < displays.count {
                newParagraph()
                var s = base
                s.alignment = .center
                appendMath(displays[k].tex, display: true, style: s, into: out, record: true)
                continue
            }
            if trimmed.isEmpty {
                // Blank lines separate paragraphs; keep one empty line.
                if !first, !(out.string.hasSuffix("\n\n")) { newParagraph() }
                continue
            }
            if isTableRow(trimmed) {
                var block = [trimmed]
                while n < lines.count {
                    let t = lines[n].trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty, isTableRow(t) else { break }
                    block.append(t)
                    n += 1
                }
                appendTable(block)
                continue
            }
            if isTableSeparator(trimmed) { continue }
            newParagraph()
            var s = base
            var body = Substring(trimmed)
            if isThematicBreak(trimmed) {
                var r = base
                r.rule = Rule(.middle, x0: 0, x1: data.frame.w)
                out.append(NSAttributedString(string: " ", attributes: attributes(r)))
                continue
            }
            var quoted = false
            while body.first == ">" { body = body.dropFirst().drop(while: { $0 == " " }); quoted = true }
            if quoted {
                s.color.a = UInt8(Double(s.color.a) * 0.65)
                s.rule = Rule(.bar, x0: s.indent + s.size * 0.3, x1: 0)
                s.indent += s.size
                s.italic = true
            }
            let hashes = body.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), body.dropFirst(hashes).first == " " {
                body = body.dropFirst(hashes).drop(while: { $0 == " " })
                while body.last == "#" { body = body.dropLast() }
                s.bold = true
                s.size = base.size * [1.6, 1.35, 1.15, 1.05, 1, 0.95][hashes - 1]
            } else if let marker = listMarker(body) {
                body = body.dropFirst(marker.length)
                var bullet = marker.ordered ?? "•"
                if body.hasPrefix("[ ] ") { bullet = "☐"; body = body.dropFirst(4) }
                else if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") { bullet = "☑"; body = body.dropFirst(4) }
                let level = quoted ? 0 : lists.items[index] ?? 0
                s.indent += contentIndent(level)
                s.hang = hang(level)
                out.append(NSAttributedString(string: bullet + "\t", attributes: attributes(s)))
            } else if !quoted, let level = lists.continuations[index] {
                // A paragraph indented under a list item belongs to it.
                s.indent += contentIndent(level)
            }
            inline(String(body), s, into: out)
        }
        return Built(text: out, math: math, color: color)
    }

    /// List structure of a box's lines, CommonMark-style: an item whose marker is indented at least as far as the
    /// open item's text is nested in it; a plain line indented that far continues it.
    struct ListScan {
        /// Line index → nesting level (0 = top) of list items.
        var items: [Int: Int] = [:]
        /// Line index → level of the item a plain line continues.
        var continuations: [Int: Int] = [:]
        /// Level → digits of the widest ordered marker («10.» → 2).
        var digits: [Int: Int] = [:]
    }

    static func scanLists(_ lines: [String]) -> ListScan {
        var scan = ListScan()
        var open: [Int] = [] // the text column of each open item
        var inFence = false
        var fence = ""
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                if !inFence { inFence = true; fence = marker } else if marker == fence { inFence = false }
                open.removeAll()
                continue
            }
            if inFence || trimmed.isEmpty { continue }
            var lead = 0
            for c in line { if c == " " { lead += 1 } else if c == "\t" { lead += 4 - lead % 4 } else { break } }
            while let top = open.last, lead < top { open.removeLast() }
            if let marker = listMarker(Substring(trimmed)) {
                let level = open.count
                scan.items[i] = level
                if let ordered = marker.ordered { scan.digits[level] = max(scan.digits[level] ?? 0, ordered.count - 1) }
                open.append(lead + marker.length)
            } else if !open.isEmpty {
                scan.continuations[i] = open.count - 1
            }
        }
        return scan
    }

    /// A table row (or its separator): starts with `|`, or has cells split by ` | `; not a heading, quote or list item.
    static func isTableRow(_ t: String) -> Bool {
        guard let f = t.first, f != "#", f != ">", listMarker(Substring(t)) == nil else { return false }
        return t.hasPrefix("|") || isTableSeparator(t) || t.contains(" | ")
    }

    /// The cells of a table row (outer pipes dropped, `\|` kept as a pipe).
    static func tableCells(_ t: String) -> [String] {
        let marked = t.replacingOccurrences(of: "\\|", with: "\u{E003}")
        var cells = marked.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{E003}", with: "|") }
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return cells
    }

    /// A TeX error message split into prose and the TeX it quotes (`true`): control sequences (`\foo`, `\\`, `\{`),
    /// drawn in the source's monospace so a backslash never looks like a bar.
    static func errorMessageRuns(_ message: String) -> [(String, Bool)] {
        var out: [(String, Bool)] = []
        var prose = ""
        var i = message.startIndex
        while i < message.endIndex {
            guard message[i] == "\\" else { prose.append(message[i]); i = message.index(after: i); continue }
            var j = message.index(after: i)
            if j < message.endIndex {
                if message[j].isASCII && message[j].isLetter {
                    while j < message.endIndex, message[j].isASCII, message[j].isLetter { j = message.index(after: j) }
                } else {
                    j = message.index(after: j)
                }
            }
            if !prose.isEmpty { out.append((prose, false)); prose = "" }
            out.append((String(message[i..<j]), true))
            i = j
        }
        if !prose.isEmpty { out.append((prose, false)) }
        return out
    }

    /// MathJax's message for a formula that is not in the box's cache (memoized after the first ask; at most
    /// `budget` seconds of engine time per box). Nil when it typesets now or MathJax is unavailable.
    static func mathErrorMessage(tex: String, display: Bool, size: Double, budget: inout Double) -> String? {
        guard budget > 0, let engine = try? MathTypesetter.shared() else { return nil }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { budget -= Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }
        do {
            _ = try engine.typeset(tex: tex, display: display, fontSize: size)
            return nil
        } catch let e as MathError {
            return e.message
        } catch {
            return nil
        }
    }

    /// Link text color: the accent blue, lighter when the text is light (dark paper); the text's alpha.
    static func linkColor(for text: RGBAColor) -> RGBAColor {
        let luminance = (0.2126 * Double(text.r) + 0.7152 * Double(text.g) + 0.0722 * Double(text.b)) / 255
        var c = luminance > 0.5 ? RGBAColor(r: 0x7A, g: 0xA8, b: 0xFF) : RGBAColor(r: 0x2B, g: 0x59, b: 0xC3)
        c.a = text.a
        return c
    }

    /// Inline Markdown: `\x` escapes, code spans, `**`/`__` bold, `*`/`_` italic, `~~` strike, links and images (their
    /// text), inline formulas.
    static func appendInline(_ text: String, style base: Style, into out: NSMutableAttributedString,
                             math: (String, Bool, Style) -> Void) {
        let spans = MathTypesetter.spans(in: text).filter { !$0.display }
        let chars = Array(text.utf16)
        var style = base
        var buffer: [UInt16] = []
        func flush() {
            guard !buffer.isEmpty else { return }
            out.append(NSAttributedString(string: String(decoding: buffer, as: UTF16.self).precomposedStringWithCanonicalMapping, attributes: attributes(style)))
            buffer.removeAll()
        }
        var i = 0
        var spanIndex = 0
        var alt = false
        func at(_ k: Int) -> UInt16? { k < chars.count ? chars[k] : nil }
        let star: UInt16 = 0x2A, under: UInt16 = 0x5F, tilde: UInt16 = 0x7E, tick: UInt16 = 0x60, back: UInt16 = 0x5C
        while i < chars.count {
            if spanIndex < spans.count, spans[spanIndex].range.lowerBound == i {
                flush()
                math(spans[spanIndex].tex, false, style)
                i = spans[spanIndex].range.upperBound
                spanIndex += 1
                continue
            }
            while spanIndex < spans.count, spans[spanIndex].range.lowerBound < i { spanIndex += 1 }
            let c = chars[i]
            if c == back, let n = at(i + 1), n < 128, "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".utf16.contains(n) {
                buffer.append(n); i += 2; continue
            }
            if c == tick, let close = chars[(i + 1)...].firstIndex(of: tick) {
                flush()
                var code = style
                code.mono = true
                out.append(NSAttributedString(string: String(decoding: chars[(i + 1)..<close], as: UTF16.self).precomposedStringWithCanonicalMapping, attributes: attributes(code)))
                i = close + 1
                continue
            }
            if (c == star || c == under), at(i + 1) == c {
                flush(); style.strong.toggle(); i += 2; continue
            }
            if c == tilde, at(i + 1) == tilde {
                flush(); style.strike.toggle(); i += 2; continue
            }
            if c == star || (c == under && isBoundary(at(i - 1)) != isBoundary(at(i + 1))) {
                flush(); style.emphasis.toggle(); i += 1; continue
            }
            if c == 0x21, at(i + 1) == 0x5B { alt = true; i += 1; continue } // "![alt](…)" → alt, as plain text
            if c == 0x5B, let close = chars[(i + 1)...].firstIndex(of: 0x5D), at(close + 1) == 0x28,
               let paren = chars[(close + 1)...].firstIndex(of: 0x29) {
                flush()
                var link = style
                link.link = !alt
                out.append(NSAttributedString(string: String(decoding: chars[(i + 1)..<close], as: UTF16.self)
                    .precomposedStringWithCanonicalMapping, attributes: attributes(link)))
                alt = false
                i = paren + 1
                continue
            }
            alt = false
            buffer.append(c)
            i += 1
        }
        flush()
    }

    static func isBoundary(_ c: UInt16?) -> Bool {
        guard let c else { return true }
        guard let u = Unicode.Scalar(c) else { return false }
        return !(CharacterSet.alphanumerics.contains(u))
    }

    static func listMarker(_ s: Substring) -> (length: Int, ordered: String?)? {
        if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("+ ") { return (2, nil) }
        let digits = s.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let rest = s.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return (digits.count + 2, digits + ".") }
        }
        return nil
    }

    static func isTableSeparator(_ t: String) -> Bool {
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") else { return false }
        return t.allSatisfy { "|-: ".contains($0) }
    }

    static func isThematicBreak(_ t: String) -> Bool {
        let compact = t.filter { $0 != " " }
        guard compact.count >= 3, let f = compact.first, "-*_".contains(f) else { return false }
        return compact.allSatisfy { $0 == f }
    }

    // MARK: Attributes

    static func alignment(_ a: TextAlign) -> CTTextAlignment {
        switch a {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        case .justify: return .justified
        }
    }

    /// `tabs`: tab stops (nil = one at `indent`, where a list item's text starts after its bullet); further tabs
    /// fall every `tabInterval` points (CoreText's default interval is 0: every tab past the last stop had no width).
    static func paragraph(alignment: CTTextAlignment, lineBreak: CTLineBreakMode = .byWordWrapping, indent: Double = 0,
                          firstLine: Double? = nil, tabs stops: [(location: Double, alignment: CTTextAlignment)]? = nil,
                          tabInterval: Double = 28) -> CTParagraphStyle {
        var align = alignment
        var mode = lineBreak
        var head = CGFloat(indent)
        var first = CGFloat(firstLine ?? indent)
        var interval = CGFloat(tabInterval)
        var tabs: CFArray? = (stops ?? [(indent, .left)]).map { CTTextTabCreate($0.alignment, $0.location, nil) } as CFArray
        return withUnsafeBytes(of: &align) { a in
            withUnsafeBytes(of: &mode) { m in
                withUnsafeBytes(of: &head) { h in
                    withUnsafeBytes(of: &first) { f in
                        withUnsafeBytes(of: &tabs) { t in
                          withUnsafeBytes(of: &interval) { iv in
                            let settings = [
                                CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: a.baseAddress!),
                                CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: m.baseAddress!),
                                CTParagraphStyleSetting(spec: .headIndent, valueSize: MemoryLayout<CGFloat>.size, value: h.baseAddress!),
                                CTParagraphStyleSetting(spec: .firstLineHeadIndent, valueSize: MemoryLayout<CGFloat>.size, value: f.baseAddress!),
                                CTParagraphStyleSetting(spec: .tabStops, valueSize: MemoryLayout<CFArray?>.size, value: t.baseAddress!),
                                CTParagraphStyleSetting(spec: .defaultTabInterval, valueSize: MemoryLayout<CGFloat>.size, value: iv.baseAddress!),
                            ]
                            return CTParagraphStyleCreate(settings, settings.count)
                          }
                        }
                    }
                }
            }
        }
    }

    static func attributes(_ s: Style) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(s.mono ? .mono : s.font, size: s.size,
                                                                         bold: s.bold || s.strong, italic: s.italic || s.emphasis),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGDisplayListRenderer.cgColor(s.link ? linkColor(for: s.color) : s.color),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph(alignment: s.alignment, indent: s.indent,
                                                                                        firstLine: s.indent - s.hang, tabs: s.tabs,
                                                                                        tabInterval: s.size * 2),
        ]
        if s.strike { a[strikeKey] = true }
        if s.link { a[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue as NSNumber }
        if let r = s.rule { a[ruleKey] = r }
        return a
    }

    /// A run that reserves the formula's metrics (`CTRunDelegate`); the formula is drawn over it afterwards.
    static func mathRun(_ m: MathCache, index: Int, style: Style) -> NSAttributedString {
        final class Box { let w: CGFloat, a: CGFloat, d: CGFloat; init(_ m: MathCache) { w = m.width; a = m.height; d = m.depth } }
        var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateVersion1, dealloc: { ref in
            Unmanaged<Box>.fromOpaque(ref).release()
        }, getAscent: { ref in
            Unmanaged<Box>.fromOpaque(ref).takeUnretainedValue().a
        }, getDescent: { ref in
            Unmanaged<Box>.fromOpaque(ref).takeUnretainedValue().d
        }, getWidth: { ref in
            Unmanaged<Box>.fromOpaque(ref).takeUnretainedValue().w
        })
        let box = Unmanaged.passRetained(Box(m)).toOpaque()
        guard let delegate = CTRunDelegateCreate(&callbacks, box) else {
            Unmanaged<Box>.fromOpaque(box).release()
            return NSAttributedString(string: "")
        }
        var attrs = attributes(style)
        attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = delegate
        attrs[mathKey] = index
        return NSAttributedString(string: "\u{FFFC}", attributes: attrs)
    }

    // MARK: Fonts

    nonisolated(unsafe) static var fontCache: [String: CTFont] = [:]
    static let fontLock = NSLock()

    /// Bundled fonts when installed (Source Serif 4, JetBrains Mono, Caveat), else the closest system font.
    static func font(_ f: TextFont, size: Double, bold: Bool, italic: Bool) -> CTFont {
        let key = "\(f.rawValue)|\(size)|\(bold)|\(italic)"
        fontLock.lock()
        defer { fontLock.unlock() }
        if let c = fontCache[key] { return c }
        var base: CTFont
        switch f {
        case .system: base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        case .serif: base = named(["Source Serif 4", "Georgia", "Times New Roman"], size)
        case .mono: base = named(["JetBrains Mono", "Menlo", "Courier"], size)
        case .hand: base = named(["Caveat", "Noteworthy", "Bradley Hand", "Marker Felt"], size)
        }
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let t = CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) { base = t }
        fontCache[key] = base
        return base
    }

    static func named(_ families: [String], _ size: Double) -> CTFont {
        for name in families {
            let f = CTFontCreateWithName(name as CFString, size, nil)
            if (CTFontCopyFamilyName(f) as String).caseInsensitiveCompare(name) == .orderedSame { return f }
        }
        return CTFontCreateWithName(families.last! as CFString, size, nil)
    }
}
