import XCTest

final class MarkdownParserTests: XCTestCase {
    func testBlocks() {
        let text = """
        # Título
        Primera línea
        segunda línea

        - uno
          - dos
        1. primero
        - [ ] pendiente
        - [x] hecha
        > cita
        ---
        ```
        let x = 1
        ```
        """
        let kinds = MarkdownParser.parse(text).map(\.kind)
        XCTAssertEqual(kinds, [
            .heading(level: 1), .paragraph, .spacer, .bullet(indent: 0), .bullet(indent: 1),
            .ordered(indent: 0, number: "1."), .task(indent: 0, checked: false), .task(indent: 0, checked: true),
            .quote, .rule, .code,
        ])
        let blocks = MarkdownParser.parse(text)
        XCTAssertEqual(blocks[1].text, "Primera línea\nsegunda línea")
        XCTAssertEqual(blocks[6].line, 7)
        XCTAssertEqual(blocks[6].text, "pendiente")
        XCTAssertEqual(blocks.last?.text, "let x = 1")
    }

    func testToggleTask() {
        XCTAssertEqual(MarkdownParser.toggleTask(in: "- [ ] comprar"), "- [x] comprar")
        XCTAssertEqual(MarkdownParser.toggleTask(in: "  * [X] hecho"), "  * [ ] hecho")
        XCTAssertNil(MarkdownParser.toggleTask(in: "- no es tarea"))
        XCTAssertNil(MarkdownParser.toggleTask(in: "texto [ ]"))
    }

    func testWikiLinksBecomeLinks() throws {
        let rendered = MarkdownParser.inline("Ver [[Roadmap#Hito 1]] y **más**")
        let links = rendered.runs.compactMap(\.link)
        XCTAssertEqual(links.count, 1)
        let url = try XCTUnwrap(links.first)
        XCTAssertEqual(url.scheme, WikiLinkURL.scheme)
        XCTAssertEqual(WikiLinkURL.target(of: url), "Roadmap#Hito 1")
        XCTAssertTrue(String(rendered.characters).contains("Roadmap › Hito 1"))
        XCTAssertFalse(String(rendered.characters).contains("**"))
    }

    func testBareURLsAreLinked() {
        let rendered = MarkdownParser.inline("Mira https://example.com/a hoy")
        XCTAssertEqual(rendered.runs.compactMap(\.link).first?.absoluteString, "https://example.com/a")
    }
}
