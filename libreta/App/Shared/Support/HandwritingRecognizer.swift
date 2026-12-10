import CoreGraphics
import Foundation
import LibretaCore
import Vision

/// «Escritura a texto» on Mac and iPad (docs/SPEC.md): on-device Vision text recognition (`.accurate`, Spanish and
/// English, language correction) over the strokes rasterized at 3× on white, black ink, highlighter left out.
/// A line Vision reads nothing in, or reads unsure, is tried again (`Pass.retries`) and the surest reading kept:
/// Vision's first pass misses or misreads short words in block capitals («HI», «LT», «EL»), which it reads without
/// language correction, with thicker ink and the line set in a wider, taller white image. Never uses the network.
enum HandwritingRecognizer {
    static let languages = ["es-ES", "en-US"]
    static let scale = 3.0

    /// How a line is rasterized and read. The first pass is the SPEC's (3×, 12 pt margin, language correction);
    /// the retries (chosen on printed-capital fixtures, `HandwritingTests.testPrintedCapitalsAreRecognized`) turn
    /// language correction off, accept any text height, draw the ink at least `inkWidth` × the line's height thick,
    /// add `verticalMargin` × its height above and below, and widen the image to `aspect` × its height (centered).
    struct Pass: Equatable {
        var inkWidth = 0.0
        var verticalMargin = 0.0
        var aspect = 0.0
        var languageCorrection = true

        static let first = Pass()
        static let retries = [
            Pass(inkWidth: 0.08, verticalMargin: 1.5, aspect: 6, languageCorrection: false),
            Pass(inkWidth: 0.12, verticalMargin: 1.5, aspect: 10, languageCorrection: false),
            Pass(inkWidth: 0.12, verticalMargin: 0, aspect: 3, languageCorrection: false),
        ]
    }

    /// The strokes drawn black on white, cropped to their bounds (+ a 12 pt margin, and what `pass` adds), at 3×.
    static func rasterize(_ strokes: [Element], pass: Pass = .first) -> CGImage? {
        let ink = strokes.filter { if case .stroke(let s, _) = $0.content { return s.tool != .highlighter } else { return false } }
        guard let first = ink.first?.bounds else { return nil }
        let inkBounds = ink.dropFirst().reduce(first) { $0.union($1.bounds) }
        var bounds = inkBounds.outsetBy(12)
        if pass.verticalMargin > 0 {
            let dy = inkBounds.h * pass.verticalMargin
            bounds = Rect(x: bounds.x, y: bounds.y - dy, w: bounds.w, h: bounds.h + 2 * dy)
        }
        if pass.aspect > 0, bounds.w < bounds.h * pass.aspect {
            let w = bounds.h * pass.aspect
            bounds = Rect(x: bounds.midX - w / 2, y: bounds.y, w: w, h: bounds.h)
        }
        let minWidth = inkBounds.h * pass.inkWidth
        let black = ink.compactMap { e -> Element? in
            guard case .stroke(var style, let blob) = e.content else { return nil }
            style.color = "#000000FF"
            style.width = max(style.width, minWidth)
            if style.tool == .pencil { style.tool = .ballpoint }
            var copy = e
            copy.content = .stroke(style, blob: blob)
            return copy
        }
        var list = DisplayList(size: Size(width: bounds.maxX, height: bounds.maxY), background: .white)
        list.layers[.content] = black.flatMap { PageRenderer.items(for: $0).items }
        let renderer = CGDisplayListRenderer(assets: nil, textDrawer: nil)
        return PageRasterizer.render(list, rect: bounds, scale: scale, renderer: renderer)
    }

    /// What the recognizer read: the text (one line per handwritten line) and the line geometry it came from.
    struct Recognition: Equatable {
        var text: String
        var lines: [HandwritingLayout.Line]
    }

    /// Recognizes handwriting line by line (lines grouped by `HandwritingLayout`, each line read on its own, in
    /// reading order); nil when nothing was recognized. The images are made here, Vision runs off the main thread,
    /// `completion` runs on the main queue.
    static func recognize(_ strokes: [Element], completion: @escaping (Recognition?) -> Void) {
        let lines = HandwritingLayout.lines(strokes)
        let byId = Dictionary(strokes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let lineStrokes = lines.map { $0.strokeIds.compactMap { byId[$0] } }
        let images = lineStrokes.map { rasterize($0) }
        DispatchQueue.global(qos: .userInitiated).async {
            // Retry images are only made for the lines the first pass read nothing in.
            let texts = zip(images, lineStrokes).map { recognizeLine(first: $0.0, strokes: $0.1) }
            DispatchQueue.main.async { completion(assemble(lines: lines, texts: texts)) }
        }
    }

    /// The same, synchronously (tests).
    static func recognizeNow(_ strokes: [Element]) -> Recognition? {
        let lines = HandwritingLayout.lines(strokes)
        let byId = Dictionary(strokes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let texts = lines.map { line -> String? in
            let strokes = line.strokeIds.compactMap { byId[$0] }
            return recognizeLine(first: rasterize(strokes), strokes: strokes)
        }
        return assemble(lines: lines, texts: texts)
    }

    private static func assemble(lines: [HandwritingLayout.Line], texts: [String?]) -> Recognition? {
        var kept: [HandwritingLayout.Line] = []
        var out: [String] = []
        for (line, text) in zip(lines, texts) {
            guard let text, !text.isEmpty else { continue }
            kept.append(line)
            out.append(text)
        }
        return out.isEmpty ? nil : Recognition(text: out.joined(separator: "\n"), lines: kept)
    }

    /// A reading this sure is taken at once; anything less (or nothing) runs the retries and keeps the surest.
    static let sureConfidence: Float = 0.9

    /// One line: the first pass's image, then — while nothing sure was read — each retry; the surest reading wins
    /// (ties: the earlier pass). Vision is sure of most handwriting at once (the cursive fixtures read at 1.0), so
    /// the retries run for the short block-capital words it hesitates on («LT» at 0.3, or nothing for «HI»).
    static func recognizeLine(first: CGImage?, strokes: [Element]) -> String? {
        var best: Reading?
        func consider(_ r: Reading?) {
            if let r, r.confidence > (best?.confidence ?? -1) { best = r }
        }
        if let first { consider(read(first, languageCorrection: true)) }
        for pass in Pass.retries where (best?.confidence ?? -1) < sureConfidence {
            guard let image = rasterize(strokes, pass: pass) else { continue }
            consider(read(image, languageCorrection: pass.languageCorrection))
        }
        return best?.text.replacingOccurrences(of: "\n", with: " ")
    }

    /// One line image: Vision's observations left to right, joined with spaces.
    static func recognizeLine(_ image: CGImage) -> String? {
        guard let text = recognizeSync(image) else { return nil }
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    /// Text read in an image and how sure Vision is of it (the least confident observation's top candidate).
    struct Reading {
        var text: String
        var confidence: Float
    }

    /// Recognized text of an image (observations top to bottom, then left to right; lines joined with newlines).
    static func recognizeSync(_ image: CGImage, languageCorrection: Bool = true) -> String? {
        read(image, languageCorrection: languageCorrection)?.text
    }

    /// Vision over one image. Without `languageCorrection` any text height is accepted too (the retries).
    static func read(_ image: CGImage, languageCorrection: Bool) -> Reading? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = languageCorrection
        if !languageCorrection { request.minimumTextHeight = 0 }
        if let supported = try? request.supportedRecognitionLanguages() {
            let langs = languages.filter { l in supported.contains { $0.hasPrefix(String(l.prefix(2))) } }
            if !langs.isEmpty { request.recognitionLanguages = langs }
        } else {
            request.recognitionLanguages = languages
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        let observations = (request.results ?? []).sorted { a, b in
            // Top to bottom (Vision's y goes up), then left to right.
            abs(a.boundingBox.midY - b.boundingBox.midY) > 0.02 ? a.boundingBox.midY > b.boundingBox.midY : a.boundingBox.minX < b.boundingBox.minX
        }
        let candidates = observations.compactMap { $0.topCandidates(1).first }
            .map { ($0.string.trimmingCharacters(in: .whitespaces), $0.confidence) }
            .filter { !$0.0.isEmpty }
        guard !candidates.isEmpty else { return nil }
        return Reading(text: candidates.map(\.0).joined(separator: "\n"), confidence: candidates.map(\.1).min() ?? 0)
    }

    /// Character accuracy of `recognized` against `expected`, ignoring case, accents and repeated spaces:
    /// 1 − edit distance / expected length (CA7 asks for ≥ 0,9).
    static func characterAccuracy(_ recognized: String, expected: String) -> Double {
        // The core's measure, so Mac, iPad and Android are judged alike.
        HandwritingLayout.characterAccuracy(recognized, expected: expected)
    }
}

