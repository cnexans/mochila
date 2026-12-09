import Foundation
import CryptoKit

/// JSON form of display lists (conformance, `libreta render --json`, debugging). Identical in the Kotlin core.
///
/// Every coordinate, width, size and opacity is rounded to 0.01 (`round2`: half away from zero, `-0` → `0`) so the
/// two cores can use their platform math and still compare exactly. Paths are SVG-like strings: commands `M x y`,
/// `L x y`, `Q cx cy x y`, `C c1x c1y c2x c2y x y`, `Z`, numbers written by `CanonicalJSON.number`, one space between
/// numbers and none between commands (`M0 70.87L595.28 70.87`).
///
/// Items: `{"fill": {d, rule, color, opacity, blend, grain?}}`, `{"stroke": {d, color, width, dash}}`,
/// `{"pdfPage": {assetId, pageIndex, rect}}`, `{"image": {assetId, frame, rotation, crop?}}`,
/// `{"text": {elementId, data}}` (data = the element's `TextData.json`, unrounded), `{"label": {text, frame, size,
/// color, weight}}`, `{"clip": {d, rule, items}}`. A list: `{size: {w, h}, background, layers: {paper, background,
/// highlighter, content}}` (every layer present, in drawing order).
public enum DisplayListJSON {
    /// `v` rounded to 0.01, half away from zero; `-0` → `0`.
    public static func round2(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        let r = (v * 100).rounded(.toNearestOrAwayFromZero) / 100
        return r == 0 ? 0 : r
    }

    static func num(_ v: Double) -> JSONValue { .number(round2(v)) }

    public static func rect(_ r: Rect) -> JSONValue {
        .object(["x": num(r.x), "y": num(r.y), "w": num(r.w), "h": num(r.h)])
    }

    /// The path string (`M0 0L10 0Z`).
    public static func pathData(_ path: VectorPath) -> String {
        var s = ""
        s.reserveCapacity(path.commands.count * 16)
        func n(_ v: Double) -> String { CanonicalJSON.number(round2(v)) }
        func p(_ pt: Point) -> String { n(pt.x) + " " + n(pt.y) }
        for c in path.commands {
            switch c {
            case .move(let a): s += "M" + p(a)
            case .line(let a): s += "L" + p(a)
            case .quad(let c1, let a): s += "Q" + p(c1) + " " + p(a)
            case .cubic(let c1, let c2, let a): s += "C" + p(c1) + " " + p(c2) + " " + p(a)
            case .close: s += "Z"
            }
        }
        return s
    }

    public static func item(_ item: DisplayItem) -> JSONValue {
        switch item {
        case .fill(let path, let paint):
            var o: [String: JSONValue] = [
                "d": .string(pathData(path)), "rule": .string(path.fillRule.rawValue), "color": .string(paint.color.hex),
                "opacity": num(paint.opacity), "blend": .string(paint.blend.rawValue),
            ]
            if let g = paint.grain {
                o["grain"] = .object(["seed": .string(String(g.seed)), "scale": num(g.scale), "strength": num(g.strength)])
            }
            return .object(["fill": .object(o)])
        case .stroke(let path, let style):
            return .object(["stroke": .object([
                "d": .string(pathData(path)), "color": .string(style.color.hex), "width": num(style.width),
                "dash": .array(style.dash.map(num)),
            ])])
        case .pdfPage(let assetId, let pageIndex, let r):
            return .object(["pdfPage": .object(["assetId": .string(assetId), "pageIndex": .int(pageIndex), "rect": rect(r)])])
        case .image(let assetId, let frame, let rotation, let crop):
            var o: [String: JSONValue] = ["assetId": .string(assetId), "frame": rect(frame), "rotation": num(rotation)]
            if let crop { o["crop"] = rect(crop) }
            return .object(["image": .object(o)])
        case .text(let t):
            return .object(["text": .object(["elementId": .string(t.elementId), "data": t.data.json])])
        case .label(let text, let frame, let size, let color, let weight):
            return .object(["label": .object([
                "text": .string(text), "frame": rect(frame), "size": num(size), "color": .string(color.hex), "weight": .int(weight),
            ])])
        case .clipped(let path, let items):
            return .object(["clip": .object([
                "d": .string(pathData(path)), "rule": .string(path.fillRule.rawValue), "items": .array(items.map { Self.item($0) }),
            ])])
        }
    }

    public static func items(_ items: [DisplayItem]) -> JSONValue { .array(items.map(item)) }

    public static func list(_ list: DisplayList) -> JSONValue {
        var layers: [String: JSONValue] = [:]
        for l in DisplayLayer.allCases { layers[l.rawValue] = items(list.layers[l] ?? []) }
        return .object([
            "size": .object(["w": num(list.size.width), "h": num(list.size.height)]),
            "background": .string(list.background.hex),
            "layers": .object(layers),
        ])
    }

    /// Lowercase sha256 hex of the canonical JSON of `value` (conformance hashes of large display lists).
    public static func sha256(_ value: JSONValue) -> String {
        SHA256.hash(data: CanonicalJSON.data(value)).map { String(format: "%02x", $0) }.joined()
    }
}
