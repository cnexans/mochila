import Foundation
import JavaScriptCore

// Math (docs/SPEC.md "Text, Markdown, Math"): MathJax 3 TeX → SVG (paths, no fonts) run headless in JavaScriptCore
// from the vendored bundle `shared/mathjax/mathjax-tex-svg.js` (the same bundle Android runs with
// androidx.javascriptengine). The SVG is cached in the text element (`TextData.math`) so rendering never needs the
// engine.

/// A TeX error, shown as the TeX source in red with MathJax's message.
public struct MathError: Error, Hashable, Sendable {
    public var tex: String
    /// MathJax's message (English, as MathJax writes it).
    public var message: String
    public init(tex: String, message: String) { self.tex = tex; self.message = message }
}

/// A formula found in Markdown text.
public struct MathSpan: Hashable, Sendable {
    public var tex: String
    /// `$$…$$` (true) or `$…$` (false).
    public var display: Bool
    /// Character range (UTF-16 offsets) of the span including delimiters.
    public var range: Range<Int>
    public init(tex: String, display: Bool, range: Range<Int>) { self.tex = tex; self.display = display; self.range = range }
}

/// MathJax in JavaScriptCore. Loading the bundle takes a few hundred milliseconds: create one per app and reuse it
/// (`shared()`). Calls are serialized by a lock, so one instance may be used from several threads.
public final class MathTypesetter {
    /// File name of the vendored bundle.
    public static let bundleFileName = "mathjax-tex-svg.js"
    /// Formulas longer than this (UTF-8 bytes) are refused without running MathJax.
    public static let maxTeXBytes = 20_000

    private let context: JSContext
    private let typesetFunction: JSValue
    private let lock = NSLock()
    /// MathJax version of the bundle ("3.2.2").
    public let version: String

    /// Loads the bundle at `bundleURL`, or the first found of: `$LIBRETA_MATHJAX`, the main bundle's resource
    /// `mathjax-tex-svg.js` (apps), next to the executable (or `../share/libreta/`, `make install`), the source
    /// tree's `shared/mathjax/` (development builds and tests). Throws `io` when there is none.
    public init(bundleURL: URL? = nil) throws {
        guard let url = bundleURL ?? Self.locateBundle() else {
            throw LibretaError(.io, "No se encuentra MathJax (\(Self.bundleFileName))",
                               hint: "Define LIBRETA_MATHJAX con la ruta del archivo shared/mathjax/\(Self.bundleFileName)")
        }
        let source: String
        do { source = try String(contentsOf: url, encoding: .utf8) } catch {
            throw LibretaError(.io, "No se puede leer MathJax: \(url.path)")
        }
        guard let ctx = JSContext() else { throw LibretaError(.io, "No se puede iniciar JavaScriptCore") }
        var failure: String?
        ctx.exceptionHandler = { _, value in failure = value?.toString() ?? "error" }
        ctx.evaluateScript("var console = {log: function(){}, warn: function(){}, error: function(){}, info: function(){}, debug: function(){}};")
        ctx.evaluateScript(source, withSourceURL: url)
        guard failure == nil, let api = ctx.objectForKeyedSubscript("LibretaMath"), !api.isUndefined,
              let fn = api.objectForKeyedSubscript("typeset"), !fn.isUndefined else {
            throw LibretaError(.io, "MathJax no se pudo cargar: \(failure ?? "falta LibretaMath")")
        }
        ctx.exceptionHandler = { _, _ in }
        context = ctx
        typesetFunction = fn
        version = api.objectForKeyedSubscript("version")?.toString() ?? ""
    }

    static func locateBundle() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["LIBRETA_MATHJAX"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let r = Bundle.main.url(forResource: "mathjax-tex-svg", withExtension: "js") { candidates.append(r) }
        // The executable's real location (argv[0] may be a bare name found through PATH).
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments.first ?? ""))
            .resolvingSymlinksInPath().deletingLastPathComponent()
        candidates.append(exe.appendingPathComponent(bundleFileName))
        candidates.append(exe.deletingLastPathComponent().appendingPathComponent("share/libreta/\(bundleFileName)"))
        // Sources/LibretaCore/Math/MathTypesetter.swift → repository root.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(root.appendingPathComponent("shared/mathjax/\(bundleFileName)"))
        return candidates.first { fm.isReadableFile(atPath: $0.path) }
    }

    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedInstance: MathTypesetter?

    /// One process-wide typesetter, loaded on first use.
    public static func shared() throws -> MathTypesetter {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let s = sharedInstance { return s }
        let s = try MathTypesetter()
        sharedInstance = s
        return s
    }

    /// TeX → SVG with metrics in points at `fontSize` (1 em = fontSize pt; `MathSVG.metrics`). Throws `MathError`
    /// for TeX errors (MathJax's message) and for empty or too long formulas.
    public func typeset(tex: String, display: Bool, fontSize: Double = 14) throws -> MathCache {
        let trimmed = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MathError(tex: tex, message: "Fórmula vacía") }
        guard tex.utf8.count <= Self.maxTeXBytes else { throw MathError(tex: tex, message: "Fórmula demasiado larga") }
        let raw: String = {
            lock.lock()
            defer { lock.unlock() }
            return typesetFunction.call(withArguments: [tex, display])?.toString() ?? ""
        }()
        guard let json = try? JSONValue.parse(raw) else { throw MathError(tex: tex, message: "MathJax no respondió") }
        if let message = json["error"]?.stringValue { throw MathError(tex: tex, message: message) }
        guard let svg = json["svg"]?.stringValue, svg.utf8.count <= Limits.maxMathSVGBytes,
              let m = MathSVG.metrics(svg: svg, fontSize: fontSize) else {
            throw MathError(tex: tex, message: "MathJax devolvió un SVG no válido")
        }
        return MathCache(tex: tex, display: display, svg: svg, width: m.width, height: m.height, depth: m.depth)
    }

    /// Shown by the apps under a text box with more than `Limits.maxFormulasPerText` distinct formulas.
    public static let tooManyFormulas = "Este cuadro tiene más de 500 fórmulas: las demás se muestran como TeX"

    /// `tooManyFormulas` when the Markdown has more distinct formulas than a text box caches, else nil
    /// (conformance `math.notice`).
    public static func formulaNotice(markdown: String) -> String? {
        var seen = Set<String>()
        for span in spans(in: markdown) {
            seen.insert((span.display ? "D" : "I") + span.tex)
            if seen.count > Limits.maxFormulasPerText { return tooManyFormulas }
        }
        return nil
    }

    /// The text element with `math` refreshed for the formulas of its Markdown, in order of first appearance, one
    /// entry per distinct (tex, display): cached entries are reused (their metrics recomputed for the text's size
    /// from the SVG, no engine), new ones typeset; failed and empty formulas get no entry (the renderer shows them as
    /// errors). Only the first `Limits.maxFormulasPerText` distinct formulas are looked at, and entries stop once
    /// their SVG would pass `Limits.maxMathBytesPerText`: the rest are shown as TeX (`formulaNotice`). Plain-mode
    /// text has no formulas.
    public func refresh(_ text: TextData) -> TextData {
        var out = text
        guard text.mode == .markdown else { out.math = []; return out }
        var cached: [String: MathCache] = [:]
        for m in text.math where cached[(m.display ? "D" : "I") + m.tex] == nil { cached[(m.display ? "D" : "I") + m.tex] = m }
        var seen = Set<String>()
        var math: [MathCache] = []
        var bytes = 0
        for span in Self.spans(in: text.markdown) {
            let key = (span.display ? "D" : "I") + span.tex
            guard seen.insert(key).inserted else { continue }
            if seen.count > Limits.maxFormulasPerText { break }
            var entry: MathCache?
            if let c = cached[key], let rescaled = MathSVG.rescaled(c, fontSize: text.size) {
                entry = rescaled
            } else {
                entry = try? typeset(tex: span.tex, display: span.display, fontSize: text.size)
            }
            guard let m = entry else { continue }
            bytes += m.svg.utf8.count
            if bytes > Limits.maxMathBytesPerText { break }
            math.append(m)
        }
        out.math = math
        return out
    }

    /// The text element's math refreshed with the shared typesetter when its Markdown has formulas (unchanged when
    /// MathJax cannot be loaded).
    public static func refreshIfNeeded(_ text: TextData) -> TextData {
        guard text.mode == .markdown else { return text.math.isEmpty ? text : { var t = text; t.math = []; return t }() }
        let spans = spans(in: text.markdown)
        if spans.isEmpty { return text.math.isEmpty ? text : { var t = text; t.math = []; return t }() }
        guard let t = try? shared() else { return text }
        return t.refresh(text)
    }

    /// Formulas of a Markdown text, with the rules of `MarkdownPlain` (conformance `math.spans`): `\$` is a literal
    /// dollar; `$$…$$` runs to the next unescaped `$$` (may span lines; its TeX is trimmed); `$…$` stays on one line,
    /// its content neither starts nor ends with whitespace and is not empty. Ranges are UTF-16 offsets.
    public static func spans(in markdown: String) -> [MathSpan] {
        let chars = Array(markdown)
        var offsets: [Int] = []
        offsets.reserveCapacity(chars.count + 1)
        var o = 0
        for c in chars { offsets.append(o); o += c.utf16.count }
        offsets.append(o)
        var out: [MathSpan] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, chars[i + 1] == "$" { i += 2; continue }
            if c == "$", i + 1 < chars.count, chars[i + 1] == "$" {
                var j = i + 2
                var found = -1
                while j + 1 < chars.count {
                    if chars[j] == "\\" { j += 2; continue }
                    if chars[j] == "$" && chars[j + 1] == "$" { found = j; break }
                    j += 1
                }
                if found >= 0 {
                    let tex = String(chars[(i + 2)..<found]).trimmingCharacters(in: .whitespacesAndNewlines)
                    out.append(MathSpan(tex: tex, display: true, range: offsets[i]..<offsets[found + 2]))
                    i = found + 2
                    continue
                }
                i += 2
                continue
            }
            if c == "$" {
                var j = i + 1
                var found = -1
                while j < chars.count, chars[j] != "\n" {
                    if chars[j] == "\\" { j += 2; continue }
                    if chars[j] == "$" { found = j; break }
                    j += 1
                }
                if found > i + 1, !chars[i + 1].isWhitespace, !chars[found - 1].isWhitespace {
                    out.append(MathSpan(tex: String(chars[(i + 1)..<found]), display: false, range: offsets[i]..<offsets[found + 1]))
                    i = found + 1
                    continue
                }
            }
            i += 1
        }
        return out
    }
}
