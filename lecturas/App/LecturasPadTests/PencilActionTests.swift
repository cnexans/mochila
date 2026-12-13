import LecturasCore
@_spi(Lecturas) import LibretaCore
import UIKit
import XCTest

/// CA20 on iPad: the Pencil's double tap / squeeze follow the system's preferred action and act on the right tool set
/// (D33: the book, the sheet the pen last wrote on, the calco row).
@MainActor
final class PencilActionTests: XCTestCase {
    func test_preferredActionsMap() {
        XCTAssertEqual(PencilAction.from(.switchPrevious), .previousTool)
        XCTAssertEqual(PencilAction.from(.switchEraser), .eraser)
        XCTAssertEqual(PencilAction.from(.showColorPalette), .palette)
        XCTAssertEqual(PencilAction.from(.ignore), .none)
        XCTAssertEqual(PencilAction.from(.showInkAttributes), .none)
        if #available(iOS 17.5, *) { XCTAssertEqual(PencilAction.from(.showContextualPalette), .palette) }
    }

    func test_CA20_previousToolOnTheBook() throws {
        let t = try TestApp()
        let book = try t.addPDF("a.pdf", title: "Doble toque", author: "Ana", pages: 3)
        AppDefaults.store.set("marker", forKey: "reader.lastTool")
        let reader = try t.open(book)
        XCTAssertEqual(reader.tool, .hand, "every opening starts in Mano (D19)")
        XCTAssertEqual(PencilRouter.perform(.previousTool, app: t.app), .book)
        XCTAssertEqual(reader.tool, .marker, "the first double tap goes to the last non-Mano tool")
        PencilRouter.perform(.previousTool, app: t.app)
        XCTAssertEqual(reader.tool, .hand)
        reader.tool = .highlight
        PencilRouter.perform(.previousTool, app: t.app)
        XCTAssertEqual(reader.tool, .hand)
        PencilRouter.perform(.previousTool, app: t.app)
        XCTAssertEqual(reader.tool, .highlight)
        AppDefaults.store.removeObject(forKey: "reader.lastTool")
    }

    func test_eraserActionInMarcadorLibreAndElsewhere() throws {
        let t = try TestApp()
        let book = try t.addPDF("b.pdf", title: "Goma", author: "Ana", pages: 3)
        let reader = try t.open(book)
        reader.tool = .marker
        PencilRouter.perform(.eraser, app: t.app)
        XCTAssertTrue(reader.markerEraser, "«cambiar a goma» in Marcador libre: its eraser")
        PencilRouter.perform(.eraser, app: t.app)
        XCTAssertFalse(reader.markerEraser)
        reader.tool = .sticky
        PencilRouter.perform(.eraser, app: t.app)
        XCTAssertEqual(reader.tool, .marker, "elsewhere: the previous tool")
    }

    func test_paletteAndIgnore() throws {
        let t = try TestApp()
        let book = try t.addPDF("c.pdf", title: "Paleta", author: "Ana", pages: 3)
        let reader = try t.open(book)
        reader.tool = .highlight
        PencilRouter.perform(.palette, app: t.app)
        XCTAssertTrue(reader.showPalette)
        reader.showPalette = false
        XCTAssertEqual(PencilRouter.perform(.none, app: t.app), .none)
        XCTAssertEqual(reader.tool, .highlight)
        t.app.closeReader()
        XCTAssertEqual(PencilRouter.perform(.previousTool, app: t.app), .none, "no reader: nothing")
    }

    func test_D33_sheetWhenThePenLastWroteThereAndCalcoRow() throws {
        let t = try TestApp()
        let book = try t.addPDF("d.pdf", title: "Hojas", author: "Ana", pages: 3)
        let reader = try t.open(book)
        reader.tool = .highlight
        let notes = reader.notes
        notes.mode = .panel
        notes.show()
        notes.tool = .ballpoint
        XCTAssertEqual(PencilRouter.target(t.app), .book, "the panel is open but the pen has not written there")
        notes.addStroke([StrokePoint(x: 10, y: 10), StrokePoint(x: 40, y: 12)])
        XCTAssertEqual(PencilRouter.target(t.app), .sheet)
        PencilRouter.perform(.eraser, app: t.app)
        XCTAssertEqual(notes.tool, .eraser)
        PencilRouter.perform(.eraser, app: t.app)
        XCTAssertEqual(notes.tool, .ballpoint)
        XCTAssertEqual(reader.tool, .highlight, "the book's tool is untouched")
        // The calco row: Mano is one of its tools.
        notes.mode = .calco
        XCTAssertTrue(notes.calcoActive)
        notes.tool = .hand
        notes.tool = .pencil
        PencilRouter.perform(.previousTool, app: t.app)
        XCTAssertEqual(notes.tool, .hand)
        // Outside the calco, Mano is not a sheet tool.
        notes.mode = .panel
        notes.tool = .text
        notes.tool = .hand
        notes.tool = .highlighter
        notes.switchToPreviousTool()
        XCTAssertNotEqual(notes.tool, .hand)
    }
}
