import Foundation
import Vision
import CoreGraphics

/// Prefer native text. Never send page images to a service or change the source.
public enum OfflineOCR {
    public static func needsRecognition(_ text: String) -> Bool {
        text.unicodeScalars.lazy.filter { $0.properties.isAlphabetic }.prefix(20).count < 20
    }

    public static func read(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["es-ES", "en-US", "fr-FR"]
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap {
                guard let candidate = $0.topCandidates(1).first, candidate.confidence >= 0.35 else { return nil }
                return candidate.string
            }.joined(separator: "\n")
        } catch { return "" }
    }

    static func text(_ native: String, document: CGPDFDocument, index: Int) -> String {
        guard needsRecognition(native) else { return native }
        return autoreleasepool {
            guard let page = document.page(at: index + 1) else { return native }
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0 else { return native }
            let height = Int(1680 * min(1, box.height / box.width))
            guard let image = CGPageRasterizer().render(document: document, pageIndex: index, height: height) else { return native }
            let result = read(image)
            return result.count > native.count ? result : native
        }
    }
}
