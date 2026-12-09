import CoreGraphics
import Foundation
import LibretaCore
import Vision

/// «Escritura a texto» on Mac and iPad (docs/SPEC.md): on-device Vision text recognition (`.accurate`, Spanish and
/// English, language correction) over the strokes rasterized at 3× on white, black ink, highlighter left out.
/// Never uses the network.
enum HandwritingRecognizer {
    static let languages = ["es-ES", "en-US"]
    static let scale = 3.0

    /// The strokes drawn black on white, cropped to their bounds (+ a margin), at 3×.
    static func rasterize(_ strokes: [Element]) -> CGImage? {
        let ink = strokes.filter { if case .stroke(let s, _) = $0.content { return s.tool != .highlighter } else { return false } }
        guard let first = ink.first?.bounds else { return nil }
        let bounds = ink.dropFirst().reduce(first) { $0.union($1.bounds) }.outsetBy(12)
        let black = ink.compactMap { e -> Element? in
            guard case .stroke(var style, let blob) = e.content else { return nil }
            style.color = "#000000FF"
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
        let images = lines.map { line in rasterize(line.strokeIds.compactMap { byId[$0] }) }
        DispatchQueue.global(qos: .userInitiated).async {
            let texts = images.map { $0.flatMap(recognizeLine) }
            DispatchQueue.main.async { completion(assemble(lines: lines, texts: texts)) }
        }
    }

    /// The same, synchronously (tests).
    static func recognizeNow(_ strokes: [Element]) -> Recognition? {
        let lines = HandwritingLayout.lines(strokes)
        let byId = Dictionary(strokes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let texts = lines.map { line in rasterize(line.strokeIds.compactMap { byId[$0] }).flatMap(recognizeLine) }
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

    /// One line image: Vision's observations left to right, joined with spaces.
    static func recognizeLine(_ image: CGImage) -> String? {
        guard let text = recognizeSync(image) else { return nil }
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    /// Recognized text of an image (observations top to bottom, then left to right; lines joined with newlines).
    static func recognizeSync(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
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
        let lines = observations.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Character accuracy of `recognized` against `expected`, ignoring case, accents and repeated spaces:
    /// 1 − edit distance / expected length (CA7 asks for ≥ 0,9).
    static func characterAccuracy(_ recognized: String, expected: String) -> Double {
        func norm(_ s: String) -> [Character] {
            let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es"))
            return Array(folded.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
        let a = norm(recognized), b = norm(expected)
        guard !b.isEmpty else { return a.isEmpty ? 1 : 0 }
        var row = Array(0...a.count)
        for (j, cb) in b.enumerated() {
            var prev = row[0]
            row[0] = j + 1
            for (i, ca) in a.enumerated() {
                let cur = row[i + 1]
                row[i + 1] = min(row[i + 1] + 1, row[i] + 1, prev + (ca == cb ? 0 : 1))
                prev = cur
            }
        }
        return max(0, 1 - Double(row[a.count]) / Double(b.count))
    }
}

