import CoreText
import Foundation
import LibretaCore
import XCTest
@testable import libreta

/// Review round 4: the CLI's CoreText drawer follows the apps' Markdown rules (App/Shared/Render/CoreTextBoxDrawer.swift):
/// weights nest, `~~strike~~` is a line through the letters (never an underline), formulas take their run's size.
final class TextDrawerTests: XCTestCase {
    func data(_ markdown: String) -> TextData {
        TextData(frame: Rect(x: 0, y: 0, w: 400, h: 200), markdown: markdown, mode: .markdown, font: .system, size: 14,
                 color: "#1C1C1EFF")
    }

    func traits(of word: String, in built: CoreTextBoxDrawer.Built) -> CTFontSymbolicTraits {
        let s = built.text.string as NSString
        let r = s.range(of: word)
        XCTAssertNotEqual(r.location, NSNotFound, word)
        let font = built.text.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: r.location, effectiveRange: nil) as! CTFont
        return CTFontGetSymbolicTraits(font)
    }

    func test_weightsNest() {
        let heading = CoreTextBoxDrawer.markdown(data("# Título **negrita** fin"))
        XCTAssertTrue(traits(of: "negrita", in: heading).contains(.traitBold))
        XCTAssertTrue(traits(of: "fin", in: heading).contains(.traitBold))
        let quote = CoreTextBoxDrawer.markdown(data("> cita *itálica* fin"))
        XCTAssertTrue(traits(of: "itálica", in: quote).contains(.traitItalic))
        XCTAssertTrue(traits(of: "fin", in: quote).contains(.traitItalic))
        let body = CoreTextBoxDrawer.markdown(data("normal **negrita** normal"))
        XCTAssertTrue(traits(of: "negrita", in: body).contains(.traitBold))
        XCTAssertFalse(traits(of: "normal", in: body).contains(.traitBold))
    }

    func test_strikeIsALineThroughNotAnUnderline() {
        let built = CoreTextBoxDrawer.markdown(data("~~tachado~~ y más"))
        let s = built.text.string as NSString
        let r = s.range(of: "tachado")
        XCTAssertNotNil(built.text.attribute(CoreTextBoxDrawer.strikeKey, at: r.location, effectiveRange: nil))
        XCTAssertNil(built.text.attribute(NSAttributedString.Key(kCTUnderlineStyleAttributeName as String), at: r.location, effectiveRange: nil))
        let line = CTLineCreateWithAttributedString(built.text)
        let segments = CoreTextBoxDrawer.strikeSegments(line, origin: .zero)
        XCTAssertEqual(segments.count, 1)
        // Through the letters: above the baseline, below the cap height.
        XCTAssertGreaterThan(segments[0].y, 2)
        XCTAssertLessThan(segments[0].y, 10)
        XCTAssertGreaterThan(segments[0].x1 - segments[0].x0, 30)
    }

    func test_formulaInAHeadingTakesTheHeadingSize() throws {
        let typesetter = try MathTypesetter.shared()
        var d = data("# Fórmula $\\alpha^2$ en título\n\n$\\alpha^2$")
        d = typesetter.refresh(d)
        XCTAssertEqual(d.math.count, 1)
        let built = CoreTextBoxDrawer.markdown(d)
        XCTAssertEqual(built.math.count, 2)
        XCTAssertGreaterThan(built.math[0].width, built.math[1].width * 1.3, "the heading's formula is heading-sized")
    }
}
