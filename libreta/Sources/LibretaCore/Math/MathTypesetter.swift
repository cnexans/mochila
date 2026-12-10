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
///
/// Budgets (hostile or absurd input must not freeze the apps): one formula may run `formulaTimeLimit` seconds
/// (JavaScriptCore's execution time limit stops it; a formula that took longer, or whose SVG exceeds
/// `MathSVG`'s parsing budget, is the error «Fórmula demasiado compleja»), and one `refresh` typesets new formulas
/// for at most `refreshTimeLimit` seconds (the rest are shown as TeX until a later refresh). Results, errors
/// included, are memoized per (tex, display), so asking again for the same formula never runs MathJax twice.
public final class MathTypesetter {
    /// File name of the vendored bundle.
    public static let bundleFileName = "mathjax-tex-svg.js"
    /// Formulas longer than this (UTF-8 bytes) are refused without running MathJax.
    public static let maxTeXBytes = 20_000
    /// Seconds one formula may take in MathJax.
    public static let formulaTimeLimit: Double = 3
    /// Seconds one `refresh` may spend typesetting formulas that are not cached.
    public static let refreshTimeLimit: Double = 8
    /// The error of a formula over `formulaTimeLimit` or the SVG parsing budget.
    public static let tooComplex = "Fórmula demasiado compleja"
    /// The error of a formula whose size at the text's font size is out of the range a stored element accepts
    /// (`MathSVG.storable`: width or height over `Limits.maxCoordinate`, e.g. `\rule{100000em}{1em}`).
    public static let tooLarge = "Fórmula demasiado grande"
    /// Memoized results: at most this many formulas and this many bytes of SVG.
    static let memoEntries = 2_000
    static let memoBytes = 32_000_000

    private let source: String
    private let sourceURL: URL
    private var context: JSContext
    private var typesetFunction: JSValue
    /// Set when the engine was stopped by the time limit (its document may be mid-conversion): reload before reuse.
    private var needsReload = false
    private let lock = NSLock()
    /// Seconds one formula may run (tests lower it).
    var timeLimit: Double = MathTypesetter.formulaTimeLimit {
        didSet { Self.setTimeLimit(context, timeLimit) }
    }
    private enum Memo { case svg(String), error(String) }
    private var memo: [String: Memo] = [:]
    private var memoOrder: [String] = []
    private var memoOrderStart = 0
    private var memoSize = 0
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
        let (ctx, fn, version) = try Self.load(source, url: url, timeLimit: Self.formulaTimeLimit)
        self.source = source
        sourceURL = url
        context = ctx
        typesetFunction = fn
        self.version = version
    }

    private static func load(_ source: String, url: URL, timeLimit: Double) throws -> (JSContext, JSValue, String) {
        guard let ctx = JSContext() else { throw LibretaError(.io, "No se puede iniciar JavaScriptCore") }
        // The limit is installed before any code is compiled, so every function checks it. Loading gets its own,
        // generous budget.
        setTimeLimit(ctx, 60)
        var failure: String?
        ctx.exceptionHandler = { _, value in failure = value?.toString() ?? "error" }
        ctx.evaluateScript("var console = {log: function(){}, warn: function(){}, error: function(){}, info: function(){}, debug: function(){}};")
        ctx.evaluateScript(source, withSourceURL: url)
        guard failure == nil, let api = ctx.objectForKeyedSubscript("LibretaMath"), !api.isUndefined,
              let fn = api.objectForKeyedSubscript("typeset"), !fn.isUndefined else {
            throw LibretaError(.io, "MathJax no se pudo cargar: \(failure ?? "falta LibretaMath")")
        }
        ctx.exceptionHandler = { _, _ in }
        setTimeLimit(ctx, timeLimit)
        return (ctx, fn, api.objectForKeyedSubscript("version")?.toString() ?? "")
    }

    private typealias SetTimeLimit = @convention(c) (JSContextGroupRef?, Double, UnsafeRawPointer?, UnsafeMutableRawPointer?) -> Void
    /// `JSContextGroupSetExecutionTimeLimit` (exported by JavaScriptCore on macOS and iOS, declared in its private
    /// headers); nil if a system ever lacks it, and then only the after-the-fact check applies.
    private static let setTimeLimitFunction: SetTimeLimit? = {
        guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(sym, to: SetTimeLimit.self)
    }()

    private static func setTimeLimit(_ ctx: JSContext, _ seconds: Double) {
        setTimeLimitFunction?(JSContextGetGroup(ctx.jsGlobalContextRef), seconds, nil, nil)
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
    /// for TeX errors (MathJax's message), for empty or too long formulas and for formulas over the budgets
    /// (`tooComplex`). Memoized per (tex, display).
    public func typeset(tex: String, display: Bool, fontSize: Double = 14) throws -> MathCache {
        try typeset(tex: tex, display: display, fontSize: fontSize, runEngine: true)!
    }

    /// `typeset`, or nil without running MathJax when the formula is not memoized and `runEngine` is false.
    private func typeset(tex: String, display: Bool, fontSize: Double, runEngine: Bool) throws -> MathCache? {
        let trimmed = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MathError(tex: tex, message: "Fórmula vacía") }
        guard tex.utf8.count <= Self.maxTeXBytes else { throw MathError(tex: tex, message: "Fórmula demasiado larga") }
        let key = (display ? "D" : "I") + tex
        let result: Memo
        lock.lock()
        if let m = memo[key] {
            result = m
            lock.unlock()
        } else {
            guard runEngine else { lock.unlock(); return nil }
            defer { lock.unlock() }
            guard let r = run(tex: tex, display: display) else { throw MathError(tex: tex, message: "MathJax no respondió") }
            result = r
            remember(key, r)
        }
        switch result {
        case .error(let message):
            throw MathError(tex: tex, message: message)
        case .svg(let svg):
            guard let m = MathSVG.metrics(svg: svg, fontSize: fontSize) else {
                throw MathError(tex: tex, message: "MathJax devolvió un SVG no válido")
            }
            let cache = MathCache(tex: tex, display: display, svg: svg, width: m.width, height: m.height, depth: m.depth)
            guard MathSVG.storable(cache) else { throw MathError(tex: tex, message: Self.tooLarge) }
            return cache
        }
    }

    /// Runs MathJax (lock held). Nil when the engine gave no answer for another reason than the budget (not
    /// memoized: it may work next time).
    private func run(tex: String, display: Bool) -> Memo? {
        if needsReload, let (ctx, fn, _) = try? Self.load(source, url: sourceURL, timeLimit: timeLimit) {
            context = ctx
            typesetFunction = fn
            needsReload = false
        }
        var terminated = false
        context.exceptionHandler = { _, value in
            if value?.toString()?.contains("terminated") == true { terminated = true }
        }
        defer { context.exceptionHandler = { _, _ in } }
        let start = DispatchTime.now().uptimeNanoseconds
        let value = typesetFunction.call(withArguments: [tex, display])
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        if terminated || elapsed > timeLimit {
            if terminated { needsReload = true }
            return .error(Self.tooComplex)
        }
        guard let raw = value?.toString(), value?.isUndefined == false, let json = try? JSONValue.parse(raw) else { return nil }
        if let message = json["error"]?.stringValue { return .error(message) }
        guard let svg = json["svg"]?.stringValue, svg.utf8.count <= Limits.maxMathSVGBytes,
              MathSVG.rootViewBox(svg) != nil else {
            return .error("MathJax devolvió un SVG no válido")
        }
        guard MathSVG.withinBudget(svg) else { return .error(Self.tooComplex) }
        return .svg(svg)
    }

    /// Adds a memo entry (lock held), evicting the oldest past `memoEntries` / `memoBytes`.
    private func remember(_ key: String, _ value: Memo) {
        let size: Int
        switch value {
        case .svg(let svg): size = svg.utf8.count + key.utf8.count
        case .error(let m): size = m.utf8.count + key.utf8.count
        }
        memo[key] = value
        memoOrder.append(key)
        memoSize += size
        while memoOrder.count - memoOrderStart > Self.memoEntries || memoSize > Self.memoBytes {
            let old = memoOrder[memoOrderStart]
            memoOrderStart += 1
            if let v = memo.removeValue(forKey: old) {
                switch v {
                case .svg(let svg): memoSize -= svg.utf8.count + old.utf8.count
                case .error(let m): memoSize -= m.utf8.count + old.utf8.count
                }
            }
        }
        if memoOrderStart > 4_096 { memoOrder.removeFirst(memoOrderStart); memoOrderStart = 0 }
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
    /// from the SVG, no engine), new ones typeset; failed and empty formulas, and formulas too large to store at
    /// the text's size (`tooLarge`), get no entry (the renderer shows them as errors). Only the first `Limits.maxFormulasPerText` distinct formulas are looked at, and entries stop once
    /// their SVG would pass `Limits.maxMathBytesPerText`: the rest are shown as TeX (`formulaNotice`). Plain-mode
    /// text has no formulas. Once `timeLimit` seconds have gone into typesetting, formulas that are neither cached
    /// nor memoized are left out (shown as TeX; a later refresh goes on with them).
    public func refresh(_ text: TextData, timeLimit: Double = MathTypesetter.refreshTimeLimit) -> TextData {
        var out = text
        guard text.mode == .markdown else { out.math = []; return out }
        var cached: [String: MathCache] = [:]
        for m in text.math where cached[(m.display ? "D" : "I") + m.tex] == nil { cached[(m.display ? "D" : "I") + m.tex] = m }
        var seen = Set<String>()
        var math: [MathCache] = []
        var bytes = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for span in Self.spans(in: text.markdown) {
            let key = (span.display ? "D" : "I") + span.tex
            guard seen.insert(key).inserted else { continue }
            if seen.count > Limits.maxFormulasPerText { break }
            var entry: MathCache?
            if let c = cached[key], let rescaled = MathSVG.rescaled(c, fontSize: text.size) {
                entry = rescaled
            } else {
                let spent = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                entry = try? typeset(tex: span.tex, display: span.display, fontSize: text.size, runEngine: spent < timeLimit)
            }
            // A cached SVG rescaled to a larger size may leave the stored range: shown as TeX (`tooLarge`), never
            // an entry that would make the whole text box invalid.
            guard let m = entry, MathSVG.storable(m) else { continue }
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
