import Foundation

// Lasso of docs/SPEC.md "Ink": free-form or rectangular polygon selection of strokes, highlighter, text boxes and
// images; move, scale, rotate, recolor, rewidth, copy/cut/paste (in-app pasteboard type + PNG), duplicate, delete;
// works across pages and notebooks. Deterministic and identical in the Kotlin core (conformance/ink: `lasso.*`).

/// Element types the lasso picks (lasso options: Trazos, Resaltador, Texto, Imágenes; all on by default).
public struct LassoFilter: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Strokes of every tool but the highlighter («Trazos»).
    public static let strokes = LassoFilter(rawValue: 1)
    /// Highlighter strokes («Resaltador»).
    public static let highlighter = LassoFilter(rawValue: 2)
    /// Text boxes, math included («Texto»).
    public static let text = LassoFilter(rawValue: 4)
    /// Images («Imágenes»).
    public static let images = LassoFilter(rawValue: 8)
    public static let all: LassoFilter = [.strokes, .highlighter, .text, .images]

    /// True when elements of this kind/tool pass the filter.
    public func admits(_ element: LibretaCore.Element) -> Bool {
        switch element.content {
        case .stroke(let style, _): return contains(style.tool == .highlighter ? .highlighter : .strokes)
        case .text: return contains(.text)
        case .image: return contains(.images)
        }
    }

    /// Names of the filter flags (`strokes`, `highlighter`, `text`, `images`), for JSON / settings.
    public var names: [String] {
        var out: [String] = []
        if contains(.strokes) { out.append("strokes") }
        if contains(.highlighter) { out.append("highlighter") }
        if contains(.text) { out.append("text") }
        if contains(.images) { out.append("images") }
        return out
    }

    public init(names: [String]) {
        var f: LassoFilter = []
        for n in names {
            switch n {
            case "strokes": f.insert(.strokes)
            case "highlighter": f.insert(.highlighter)
            case "text": f.insert(.text)
            case "images": f.insert(.images)
            default: break
            }
        }
        self = f
    }
}

/// Lasso selection and the edits applied to a selection.
///
/// Containment (docs/SPEC.md): a stroke is selected when at least half of its samples are inside the lasso
/// polygon (even-odd rule, the polygon closed back to its first vertex), or when its ink crosses the lasso edge
/// (some centerline segment comes within `InkGeometry.reach` of a polygon edge); a text box or image when its
/// frame's center is inside, or at least half of the frame's area (the rotated frame for images) is inside (area of
/// the lasso polygon clipped to the frame, Sutherland–Hodgman, absolute value).
///
/// Transforms (`transform`): stroke points go through the affine transform; the azimuth turns with the rotation
/// (`atan2(b, a)` in degrees) so pencil shading and the highlighter's chisel rotate with the ink; with `scaleWidths`
/// the width is multiplied by `AffineTransform.scaleFactor` (√|det|), clamped to `Limits.strokeWidthRange`; a
/// fitted `shape` has its params transformed too. Text boxes: the frame's center is transformed, its size scaled
/// by the axis scales (`sx = hypot(a, b)`, `sy = |det| / sx`), the font size and cached math metrics by
/// `scaleFactor` (text boxes stay upright). Images: center transformed, size × the scales along the image's own
/// axes (`imageScales`), rotation + the transform's rotation.
public enum Lasso {
    /// Pasteboard type of copied elements (the payload is `pasteboardData`).
    public static let pasteboardType = "dev.libreta.elements"
    /// Most elements one pasteboard payload may carry.
    public static let maxPasteboardElements = 100_000
    /// Largest pasteboard payload accepted (bytes).
    public static let maxPasteboardBytes = 512 * 1024 * 1024

    /// Ids of `elements` selected by the closed `polygon` (page coordinates), see the type's documentation.
    /// Order = order of `elements` (z order). Fewer than 3 polygon vertices select nothing.
    public static func select(polygon: [Point], elements: [Element], filter: LassoFilter = .all) throws -> [String] {
        let poly = polygon.filter { $0.x.isFinite && $0.y.isFinite }
        guard poly.count >= 3, let polyBounds = Rect.bounding(poly) else { return [] }
        let prepared = Prepared(poly)
        var out: [String] = []
        for e in elements where filter.admits(e) {
            guard e.bounds.intersects(polyBounds) else { continue }
            switch e.content {
            case .stroke(let style, _):
                if strokeSelected(try e.strokePoints(), style: style, polygon: prepared) { out.append(e.id) }
            case .text(let t):
                if frameSelected(corners: corners(of: t.frame, rotation: 0), polygon: poly) { out.append(e.id) }
            case .image(let img):
                if frameSelected(corners: corners(of: img.frame, rotation: img.rotation), polygon: poly) { out.append(e.id) }
            }
        }
        return out
    }

    /// The rectangular lasso's polygon from two corners (drag start / current point), clockwise from the top-left.
    public static func rectangle(from a: Point, to b: Point) -> [Point] {
        let r = Rect(minX: a.x, minY: a.y, maxX: b.x, maxY: b.y)
        return [Point(r.minX, r.minY), Point(r.maxX, r.minY), Point(r.maxX, r.maxY), Point(r.minX, r.maxY)]
    }

    /// «Seleccionar todo»: ids of every element passing `filter`, in z order.
    public static func selectAll(_ elements: [Element], filter: LassoFilter = .all) -> [String] {
        elements.filter { filter.admits($0) }.map(\.id)
    }

    /// Tap selection: the topmost text box or image under `point` (images by their rotated frame), or — with
    /// `includeStrokes` — the topmost element of any kind within `tolerance` (strokes by `InkGeometry.hitTest`).
    /// `elements` in z order (last = top).
    public static func tapTarget(point: Point, elements: [Element], tolerance: Double = 0, includeStrokes: Bool = false,
                                 filter: LassoFilter = .all) throws -> String? {
        for e in elements.reversed() where filter.admits(e) {
            if case .stroke = e.content, !includeStrokes { continue }
            if try InkGeometry.hitTest(e, point: point, tolerance: tolerance) { return e.id }
        }
        return nil
    }

    /// The lasso polygon with its edges' bounding boxes (prepared once per selection).
    struct Prepared {
        let points: [Point]
        let edgeBounds: [Rect]
        init(_ points: [Point]) {
            self.points = points
            var eb: [Rect] = []
            eb.reserveCapacity(points.count)
            for j in 0..<points.count {
                let a = points[j], b = points[(j + 1) % points.count]
                eb.append(Rect(minX: a.x, minY: a.y, maxX: b.x, maxY: b.y))
            }
            edgeBounds = eb
        }

        /// True when the segment a–b comes within `r` of a lasso edge.
        func touchesEdge(_ a: Point, _ b: Point, _ r: Double) -> Bool {
            let sb = Rect(minX: a.x, minY: a.y, maxX: b.x, maxY: b.y).outsetBy(r)
            let r2 = r * r
            for j in 0..<points.count where edgeBounds[j].intersects(sb) {
                if InkMath.segmentSegmentDistanceSquared(a, b, points[j], points[(j + 1) % points.count]) <= r2 { return true }
            }
            return false
        }
    }

    static func strokeSelected(_ pts: [StrokePoint], style: StrokeStyle, polygon: Prepared) -> Bool {
        guard !pts.isEmpty else { return false }
        var inside = 0
        for p in pts where InkMath.pointInPolygon(p.x, p.y, polygon.points) { inside += 1 }
        if inside * 2 >= pts.count { return true }
        // Ink crossing the lasso edge.
        if pts.count == 1 { return polygon.touchesEdge(pts[0].point, pts[0].point, InkGeometry.reach(pts[0], style: style)) }
        var prevReach = InkGeometry.reach(pts[0], style: style)
        for i in 1..<pts.count {
            let rb = InkGeometry.reach(pts[i], style: style)
            if polygon.touchesEdge(pts[i - 1].point, pts[i].point, max(prevReach, rb)) { return true }
            prevReach = rb
        }
        return false
    }

    /// Corners of a frame rotated by `rotation` degrees (clockwise) about its center.
    static func corners(of frame: Rect, rotation: Double) -> [Point] {
        let pts = [Point(frame.minX, frame.minY), Point(frame.maxX, frame.minY),
                   Point(frame.maxX, frame.maxY), Point(frame.minX, frame.maxY)]
        guard rotation.isFinite, rotation.truncatingRemainder(dividingBy: 360) != 0 else { return pts }
        let c = frame.center
        let rad = rotation * Double.pi / 180
        let cs = cos(rad), sn = sin(rad)
        return pts.map { p in
            let dx = p.x - c.x, dy = p.y - c.y
            return Point(c.x + cs * dx - sn * dy, c.y + sn * dx + cs * dy)
        }
    }

    static func frameSelected(corners: [Point], polygon: [Point]) -> Bool {
        let cx = (corners[0].x + corners[2].x) / 2, cy = (corners[0].y + corners[2].y) / 2
        if InkMath.pointInPolygon(cx, cy, polygon) { return true }
        let area = abs(InkMath.signedArea(corners))
        guard area > 0 else { return false }
        let clipped = InkMath.clip(polygon, toConvex: corners)
        return abs(InkMath.signedArea(clipped)) * 2 >= area
    }

    /// Union of the bounds of `elements` (selection handles), nil when empty.
    public static func selectionBounds(_ elements: [Element]) -> Rect? {
        elements.map(\.bounds).reduce(nil) { acc, r in acc.map { $0.union(r) } ?? r }
    }

    // MARK: Transforms

    /// Rotation of a transform in degrees (`atan2(b, a)`, clockwise on screen).
    public static func rotationDegrees(_ t: AffineTransform) -> Double {
        atan2(t.b, t.a) * 180 / Double.pi
    }

    /// Axis scales of a transform: `sx = hypot(a, b)`, `sy = |det| / sx`.
    public static func axisScales(_ t: AffineTransform) -> (sx: Double, sy: Double) {
        let sx = hypot(t.a, t.b)
        let det = abs(t.a * t.d - t.b * t.c)
        return (sx, sx > 0 ? det / sx : 0)
    }

    /// Scales of an image's own width and height under `t` (its frame is in the image's unrotated axes, while
    /// `axisScales` are the page's). With `t` = rotation(φ) · scale(sx, sy) (no shear, what the handles make):
    /// an image turned by a multiple of 90° scales along its own axes, (sx, sy) at 0° / 180° and (sy, sx) at
    /// 90° / 270°, so it fills the box the user dragged; any other rotation under a non-uniform scale (or a shear)
    /// would need a skewed image, so it scales uniformly by √|det| and keeps its shape. "Multiple of 90°" and
    /// "uniform" are within 1e-9 (relative), identically in both cores.
    static func imageScales(_ t: AffineTransform, rotation: Double) -> (Double, Double) {
        let (sx, sy) = axisScales(t)
        let tolerance = 1e-9 * max(sx, sy)
        let shear = sx > 0 ? (t.a * t.c + t.b * t.d) / sx : 0
        let quarters = rotation.isFinite ? rotation / 90 : 0
        let nearest = quarters.rounded()
        if abs(quarters - nearest) <= 1e-9 {
            return abs(nearest).truncatingRemainder(dividingBy: 2) == 1 ? (sy, sx) : (sx, sy)
        }
        if abs(sx - sy) <= tolerance && abs(shear) <= tolerance { return (sx, sy) }
        let f = t.scaleFactor
        return (f, f)
    }

    /// The transform for a selection gesture: scale by (sx, sy) and rotate by `degrees` (clockwise) about `pivot`,
    /// then translate by (dx, dy).
    public static func gestureTransform(pivot: Point, sx: Double = 1, sy: Double = 1, degrees: Double = 0,
                                        dx: Double = 0, dy: Double = 0) -> AffineTransform {
        var t = AffineTransform.translation(-pivot.x, -pivot.y).concatenating(.scale(sx, sy))
        if degrees != 0 { t = t.concatenating(.rotation(degrees * Double.pi / 180)) }
        return t.concatenating(.translation(pivot.x + dx, pivot.y + dy))
    }

    /// Elements with `transform` applied (see the type's documentation). Ids, pages and z keys are kept; store them
    /// with `OperationLog.updateElements(_, kind: .transform)` (one undo step per gesture). Throws `invalid` when a
    /// transformed stroke leaves the coordinate range.
    public static func transform(_ elements: [Element], by transform: AffineTransform, scaleWidths: Bool = true) throws -> [Element] {
        let values = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
        guard values.allSatisfy(\.isFinite) else { throw LibretaError(.invalid, "Transformación no válida") }
        return try elements.map { e in
            var out = e
            out.content = try transformed(e.content, by: transform, scaleWidths: scaleWidths)
            out.bounds = try out.content.bounds()
            return out
        }
    }

    static func transformed(_ content: ElementContent, by t: AffineTransform, scaleWidths: Bool) throws -> ElementContent {
        let rot = rotationDegrees(t)
        let (sx, sy) = axisScales(t)
        let factor = t.scaleFactor
        switch content {
        case .stroke(var style, let blob):
            let pts = try StrokeBlob.decode(blob).points
            let moved = pts.map { p -> StrokePoint in
                var q = p
                let np = t.apply(p.point)
                q.x = np.x; q.y = np.y
                if rot != 0 { q.azimuth = InkMath.normalizeDegrees(p.azimuth + rot) }
                return q
            }
            if scaleWidths && factor != 1 {
                style.width = InkMath.clamp(style.width * factor, Limits.strokeWidthRange.lowerBound, Limits.strokeWidthRange.upperBound)
            }
            if let shape = style.shape { style.shape = ShapeFitter.transformed(shape, by: t) }
            return try .stroke(style, points: moved)
        case .text(var data):
            let c = t.apply(data.frame.center)
            let w = data.frame.w * sx, h = data.frame.h * sy
            data.frame = Rect(x: c.x - w / 2, y: c.y - h / 2, w: w, h: h)
            if factor != 1 {
                data.size = InkMath.clamp(data.size * factor, Limits.textSizeRange.lowerBound, Limits.textSizeRange.upperBound)
                data.math = data.math.map { m in
                    var m = m
                    m.width *= factor; m.height *= factor; m.depth *= factor
                    return m
                }
            }
            return .text(data)
        case .image(var data):
            let c = t.apply(data.frame.center)
            let (ix, iy) = imageScales(t, rotation: data.rotation)
            let w = data.frame.w * ix, h = data.frame.h * iy
            data.frame = Rect(x: c.x - w / 2, y: c.y - h / 2, w: w, h: h)
            if rot != 0 {
                var r = InkMath.normalizeDegrees(data.rotation + rot)
                if r > 180 { r -= 360 }
                data.rotation = r
            }
            return .image(data)
        }
    }

    /// Strokes and text boxes recolored (`#RRGGBB` or `#RRGGBBAA`); images unchanged. Highlighter strokes take the
    /// new RGB and keep their alpha. An invalid color changes nothing.
    public static func recolor(_ elements: [Element], color: String) -> [Element] {
        guard let rgba = RGBAColor(hex: color) else { return elements }
        return elements.map { e in
            var out = e
            switch e.content {
            case .stroke(var style, let blob):
                if style.tool == .highlighter {
                    var c = rgba
                    c.a = style.rgba.a
                    style.color = c.hex
                } else {
                    style.color = rgba.hex
                }
                out.content = .stroke(style, blob: blob)
            case .text(var data):
                data.color = rgba.hex
                out.content = .text(data)
            case .image:
                break
            }
            return out
        }
    }

    /// Strokes with a new nominal width (points, clamped to `Limits.strokeWidthRange`); other elements unchanged.
    /// Bounds are recomputed.
    public static func rewidth(_ elements: [Element], width: Double) -> [Element] {
        guard width.isFinite else { return elements }
        let w = InkMath.clamp(width, Limits.strokeWidthRange.lowerBound, Limits.strokeWidthRange.upperBound)
        return elements.map { e in
            guard case .stroke(var style, let blob) = e.content else { return e }
            var out = e
            style.width = w
            out.content = .stroke(style, blob: blob)
            if let b = try? out.content.bounds() { out.bounds = b }
            return out
        }
    }

    /// Contents for "duplicate" / paste: the elements' content offset by (dx, dy), ready for
    /// `OperationLog.addElements` on any page (relative z order kept).
    public static func duplicate(_ elements: [Element], dx: Double, dy: Double) throws -> [ElementContent] {
        guard dx.isFinite, dy.isFinite else { throw LibretaError(.invalid, "Desplazamiento no válido") }
        // Copies keep the originals' pencil grain (`keepingGrain`).
        if dx == 0 && dy == 0 { return elements.map { $0.content.keepingGrain(of: $0.id) } }
        let t = AffineTransform.translation(dx, dy)
        return try elements.map { try transformed($0.content.keepingGrain(of: $0.id), by: t, scaleWidths: false) }
    }

    // MARK: Pasteboard

    /// In-app pasteboard payload of a selection: canonical JSON `{"format":"libreta-elements","version":1,
    /// "elements":[{kind, data, stroke?}]}` in z order (strokes with their LBS1 blob in base64; images by asset id —
    /// pasting into a library without that asset falls back to the PNG flavor).
    public static func pasteboardData(_ elements: [Element]) -> Data {
        CanonicalJSON.data(.object([
            "format": .string("libreta-elements"),
            "version": .int(1),
            "elements": .array(elements.map { e in
                var o: [String: JSONValue] = ["kind": .string(e.kind.rawValue), "data": e.content.keepingGrain(of: e.id).dataJSON]
                if let b = e.content.strokeBlob { o["stroke"] = .string(b.base64EncodedString()) }
                return .object(o)
            }),
        ]))
    }

    /// Contents decoded from `pasteboardData` (validated like stored elements), positioned as copied.
    public static func contents(fromPasteboard data: Data) throws -> [ElementContent] {
        func bad(_ why: String) -> LibretaError {
            LibretaError(.invalid, "El portapapeles no contiene elementos de Libreta válidos: \(why)")
        }
        guard data.count <= maxPasteboardBytes else { throw bad("demasiado grande") }
        let root: JSONValue
        do { root = try JSONValue.parse(data) } catch { throw bad("no es JSON") }
        guard root["format"]?.stringValue == "libreta-elements" else { throw bad("formato desconocido") }
        guard root["version"]?.intValue == 1 else { throw bad("versión no compatible") }
        guard let items = root["elements"]?.arrayValue else { throw bad("faltan los elementos") }
        guard items.count <= maxPasteboardElements else { throw bad("demasiados elementos (\(items.count))") }
        return try items.map { item in
            guard let kindName = item["kind"]?.stringValue, let kind = ElementKind(rawValue: kindName) else {
                throw bad("tipo de elemento desconocido")
            }
            var blob: Data?
            if kind == .stroke {
                guard let s = item["stroke"]?.stringValue, Base64Text.isCanonical(s), let d = Data(base64Encoded: s) else {
                    throw bad("trazo sin puntos válidos")
                }
                blob = d
            }
            return try ElementContent(kind: kind, data: item["data"], strokeBlob: blob)
        }
    }
}
