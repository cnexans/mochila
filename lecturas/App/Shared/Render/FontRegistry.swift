import CoreGraphics
import CoreText
import Foundation
import LibretaCore

/// Registers the bundled OFL fonts (Inter, STIX Two Text from `shared/fonts/`, copied as the `fonts` resource folder;
/// Caveat from Libreta's `shared/fonts`, copied to the bundle root) for this process, and installs the text drawer the
/// core renderer uses for sheet text boxes.
enum FontRegistry {
    private static var done = false
    private static let lock = NSLock()

    /// Family names as registered.
    static let interFamily = "Inter Variable"
    static let stixFamily = "STIX Two Text"
    static let caveatFamily = "Caveat"

    /// Idempotent. Logic tests (no app bundle) fall back to the source tree.
    static func registerBundledFonts() {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        for url in fontURLs() {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        TextBoxDrawers.standard = AppTextBoxDrawer()
    }

    /// Every bundled font file (`.ttf`), app bundle first, then the source tree (tests).
    static func fontURLs() -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL {
            dirs.append(r.appendingPathComponent("fonts", isDirectory: true))
            dirs.append(r)
        }
        let root = sourceRoot
        dirs.append(root.appendingPathComponent("shared/fonts", isDirectory: true))
        dirs.append(root.deletingLastPathComponent().appendingPathComponent("libreta/shared/fonts", isDirectory: true))
        var seen = Set<String>()
        for dir in dirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for n in names.sorted() where (n.hasSuffix(".ttf") || n.hasSuffix(".otf")) && !seen.contains(n) {
                // From Libreta's folder only Caveat (one copy in the monorepo).
                if dir.path.contains("libreta/shared/fonts"), !n.hasPrefix("Caveat") { continue }
                seen.insert(n)
                out.append(dir.appendingPathComponent(n))
            }
        }
        return out
    }

    /// The directory holding the reader fonts the EPUB web view loads (`STIXTwoText-Variable.ttf`, `InterVariable.ttf`).
    static func readerFontURL(_ name: String) -> URL? {
        for url in fontURLs() where url.lastPathComponent == name { return url }
        return nil
    }

    /// App/Shared/Render/FontRegistry.swift → the `lecturas/` folder.
    static var sourceRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    static func ctFont(family: String, size: CGFloat, weight: CGFloat = 400, italic: Bool = false) -> CTFont {
        var traits: [CFString: Any] = [:]
        if italic { traits[kCTFontSymbolicTrait] = CTFontSymbolicTraits.traitItalic.rawValue }
        let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: traits]
        let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        var font = CTFontCreateWithFontDescriptor(desc, size, nil)
        if weight != 400 {
            // Variable fonts: the 'wght' axis.
            let wghtTag = 0x77676874 // 'wght'
            let varied = CTFontDescriptorCreateCopyWithVariation(CTFontCopyFontDescriptor(font), wghtTag as CFNumber, weight)
            font = CTFontCreateWithFontDescriptor(varied, size, nil)
        }
        return font
    }
}

/// Draws sheet text boxes (plain text, fonts Sistema / Serif / Manuscrita) with the bundled fonts.
struct AppTextBoxDrawer: TextBoxDrawing {
    static func font(_ f: TextFont, size: Double, weight: Int = 400) -> CTFont {
        switch f {
        case .serif: return FontRegistry.ctFont(family: FontRegistry.stixFamily, size: CGFloat(size), weight: CGFloat(weight))
        case .hand: return FontRegistry.ctFont(family: FontRegistry.caveatFamily, size: CGFloat(size) * 1.25, weight: CGFloat(weight))
        case .mono: return CTFontCreateWithName("Menlo" as CFString, CGFloat(size), nil)
        case .system: return FontRegistry.ctFont(family: FontRegistry.interFamily, size: CGFloat(size), weight: CGFloat(weight))
        }
    }

    static func attributed(_ text: String, font: CTFont, color: CGColor, align: CTTextAlignment) -> NSAttributedString {
        var alignment = align
        let setting = withUnsafeBytes(of: &alignment) { raw in
            CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: raw.baseAddress!)
        }
        let style = [setting].withUnsafeBufferPointer { CTParagraphStyleCreate($0.baseAddress!, 1) }
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ])
    }

    /// Height the text needs at `width`.
    static func fittingHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let fs = CTFramesetterCreateWithAttributedString(text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return ceil(fit.height)
    }

    static func drawFrame(_ text: NSAttributedString, frame: Rect, in ctx: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: frame.w, height: .greatestFiniteMagnitude), nil)
        let height = max(frame.h, ceil(fit.height) + 2)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: frame.w, height: height), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.saveGState()
        ctx.translateBy(x: frame.x, y: frame.y + height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        CTFrameDraw(ctFrame, ctx)
        ctx.restoreGState()
    }

    func draw(_ item: TextBoxItem, in context: CGContext, renderer: CGDisplayListRenderer) {
        let d = item.data
        guard d.frame.w > 0 else { return }
        let align: CTTextAlignment = d.align == .center ? .center : d.align == .right ? .right : d.align == .justify ? .justified : .left
        let color = CGColors.color(d.color)
        Self.drawFrame(Self.attributed(d.markdown, font: Self.font(d.font, size: d.size), color: color, align: align), frame: d.frame, in: context)
    }

    func drawLabel(_ text: String, frame: Rect, size: Double, color: RGBAColor, weight: Int, in context: CGContext) {
        let cg = CGColor(srgbRed: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255, alpha: Double(color.a) / 255)
        Self.drawFrame(Self.attributed(text, font: Self.font(.system, size: size, weight: weight), color: cg, align: .center),
                       frame: frame, in: context)
    }
}
