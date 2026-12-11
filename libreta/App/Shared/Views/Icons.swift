import SwiftUI

/// The toolbar icons of the approved mockups (24 × 24 outline drawings, stroke 1.8), drawn from their SVG path data.
enum AppIcon: String, CaseIterable {
    case hand, ballpoint, fountain, pencil, marker, highlighter, eraser, lasso, handwriting, shapes, text, formula, image
    case thumbnails, search, addPage, export, more, folder

    /// Path data (subset of SVG: M L H V C Z, absolute and relative) + extra primitives.
    fileprivate var parts: [IconPart] {
        switch self {
        // «Mano» is the SF Symbol `hand.raised` (`systemSymbol`), the platforms' own hand.
        case .hand: return []
        case .ballpoint: return [.path("M5 19l2-6 9-9 4 4-9 9z"), .path("M14 6l4 4")]
        case .fountain: return [.path("M12 3l5 7-5 11-5-11z"), .path("M12 10v5")]
        case .pencil: return [.path("M4 20l1-4L16 5l3 3L8 19z"), .path("M4 20l4-1")]
        case .marker: return [.path("M9 15l8-8 3 3-8 8z"), .path("M9 15l-4 5h5l2-2")]
        case .highlighter: return [.path("M8 16l2-6 6-6 4 4-6 6z"), .path("M8 16l-3 4h7")]
        case .eraser: return [.path("M4 15l9-9 7 7-7 7H9z"), .path("M9 20h11")]
        case .lasso: return [.ellipse(12, 10, 8, 5, dashed: true), .path("M8 15c-1 2 0 4 2 5")]
        case .handwriting: return [.path("M3 18l4-12 4 12M4.5 14h5"), .path("M13 20l1.5-4 6-6 2.5 2.5-6 6z")]
        case .shapes: return [.rect(3, 10, 10, 10, 1), .ellipse(15, 9, 6, 6, dashed: false)]
        case .text: return [.path("M5 7V4h14v3M12 4v16M9 20h6")]
        case .formula: return [.path("M17 5H7l6 7-6 7h10")]
        case .image: return [.rect(3, 5, 18, 14, 2), .path("M3 16l5-5 4 4 3-3 6 6"), .ellipse(16, 9, 1.5, 1.5, dashed: false)]
        case .thumbnails: return [.rect(4, 4, 7, 7, 1), .rect(13, 4, 7, 7, 1), .rect(4, 13, 7, 7, 1), .rect(13, 13, 7, 7, 1)]
        case .search: return [.ellipse(11, 11, 6, 6, dashed: false), .path("M16 16l4 4")]
        case .addPage: return [.path("M6 3h8l4 4v14H6z"), .path("M12 10v7M8.5 13.5h7")]
        case .export: return [.path("M12 15V3M7 8l5-5 5 5"), .path("M5 13v7h14v-7")]
        case .more: return [.dot(5, 12, 1.8), .dot(12, 12, 1.8), .dot(19, 12, 1.8)]
        case .folder: return [.path("M3 6h7l2 2h9v11H3z")]
        }
    }
}

fileprivate enum IconPart {
    case path(String)
    case rect(Double, Double, Double, Double, Double)
    case ellipse(Double, Double, Double, Double, dashed: Bool)
    case dot(Double, Double, Double)
}

extension AppIcon {
    /// Icons drawn with an SF Symbol instead of path data.
    var systemSymbol: String? { self == .hand ? "hand.raised" : nil }
}

/// An `AppIcon` drawn at `size` with the current foreground style.
struct IconView: View {
    let icon: AppIcon
    var size: CGFloat = 20
    var lineWidth: CGFloat = 1.8

    var body: some View {
        if let symbol = icon.systemSymbol {
            Image(systemName: symbol)
                .font(.system(size: size * 0.82, weight: .regular))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            drawn
        }
    }

    private var drawn: some View {
        Canvas { ctx, canvasSize in
            let s = canvasSize.width / 24
            let t = CGAffineTransform(scaleX: s, y: s)
            let style = SwiftUI.StrokeStyle(lineWidth: lineWidth * s, lineCap: .round, lineJoin: .round)
            for part in icon.parts {
                switch part {
                case .path(let d):
                    ctx.stroke(IconPathParser.parse(d).applying(t), with: .foreground, style: style)
                case .rect(let x, let y, let w, let h, let r):
                    ctx.stroke(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r).applying(t),
                               with: .foreground, style: style)
                case .ellipse(let cx, let cy, let rx, let ry, let dashed):
                    var st = style
                    if dashed { st.dash = [3 * s, 2.5 * s] }
                    ctx.stroke(Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry)).applying(t),
                               with: .foreground, style: st)
                case .dot(let cx, let cy, let r):
                    ctx.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)).applying(t), with: .foreground)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Parser of the SVG path subset the icons use (M L H V C Z, absolute and relative; implicit repeats).
enum IconPathParser {
    static func parse(_ d: String) -> Path {
        var path = Path()
        var tokens: [String] = []
        var current = ""
        for ch in d {
            if ch.isLetter {
                if !current.isEmpty { tokens.append(current); current = "" }
                tokens.append(String(ch))
            } else if ch == "-" {
                if !current.isEmpty && current.last != "e" { tokens.append(current); current = "" }
                current.append(ch)
            } else if ch == " " || ch == "," {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else if ch == "." && current.contains(".") {
                tokens.append(current); current = "."
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }

        var i = 0
        var cmd: Character = "M"
        var p = CGPoint.zero
        var start = CGPoint.zero
        func num() -> CGFloat { defer { i += 1 }; return CGFloat(Double(tokens[i]) ?? 0) }
        func hasNumber() -> Bool { i < tokens.count && !(tokens[i].first?.isLetter ?? false) }
        while i < tokens.count {
            if let c = tokens[i].first, c.isLetter { cmd = c; i += 1 }
            let rel = cmd.isLowercase
            switch cmd.uppercased().first! {
            case "M":
                guard hasNumber() else { break }
                let x = num(), y = num()
                p = rel ? CGPoint(x: p.x + x, y: p.y + y) : CGPoint(x: x, y: y)
                path.move(to: p)
                start = p
                cmd = rel ? "l" : "L"
            case "L":
                guard hasNumber() else { break }
                let x = num(), y = num()
                p = rel ? CGPoint(x: p.x + x, y: p.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: p)
            case "H":
                guard hasNumber() else { break }
                let x = num()
                p = CGPoint(x: rel ? p.x + x : x, y: p.y)
                path.addLine(to: p)
            case "V":
                guard hasNumber() else { break }
                let y = num()
                p = CGPoint(x: p.x, y: rel ? p.y + y : y)
                path.addLine(to: p)
            case "C":
                guard hasNumber() else { break }
                var c1 = CGPoint(x: num(), y: num()), c2 = CGPoint(x: num(), y: num()), e = CGPoint(x: num(), y: num())
                if rel {
                    c1 = CGPoint(x: p.x + c1.x, y: p.y + c1.y); c2 = CGPoint(x: p.x + c2.x, y: p.y + c2.y)
                    e = CGPoint(x: p.x + e.x, y: p.y + e.y)
                }
                path.addCurve(to: e, control1: c1, control2: c2)
                p = e
            case "Z":
                path.closeSubpath()
                p = start
                if !hasNumber() { continue }
            default:
                i += 1
            }
            if !hasNumber(), i < tokens.count, !(tokens[i].first?.isLetter ?? false) { i += 1 }
        }
        return path
    }
}
