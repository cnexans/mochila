import AppKit
import LibretaCore
import PDFKit
import XCTest

/// Editor acceptance criteria (docs/SPEC.md CA2, CA5, CA6, CA7, CA8, CA9, CA11) and the thumbnails sidebar.
final class EditorUITests: LibretaUITestCase {
    private func openSeeded(_ title: String = "Apuntes", pages: Int = 1, paper: PaperSpec = .default,
                            seed: (Notebook) throws -> Void = { _ in }) throws -> Notebook {
        let nb = try library.makeNotebook(title, pages: pages, paper: paper)
        try seed(nb)
        openNotebookId = nb.id
        launch(notebook: nb.id)
        return nb
    }

    /// CA2: the five pens draw (mouse drags); after relaunch the strokes are identical, read by a second process
    /// (the `libreta` CLI on the same library).
    func test_CA2_fiveToolsDrawAndStrokesSurviveRelaunch() throws {
        let cli = try LibretaCLI(home: library.home)
        let nb = try openSeeded()
        // Round 3: right after the notebook opens (before any click on the page) the shortcuts already work, and
        // still do after a tool was picked in the bar.
        XCTAssertTrue(page(1).waitForExistence(timeout: 20))
        app.typeKey("h", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.element(AccessibilityID.tool("highlighter")).isSelected }, "H right after opening")
        selectTool("pencil")
        app.typeKey("m", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.element(AccessibilityID.tool("marker")).isSelected }, "M after a click in the tool bar")
        let tools = ["ballpoint", "fountain", "pencil", "marker", "highlighter"]
        for (i, tool) in tools.enumerated() {
            selectTool(tool)
            let y = 120.0 + Double(i) * 70
            drag(from: (80, y), to: (420, y + 30))
            waitForElements(nb.id, count: i + 1)
        }
        let stored = try library.elements(nb.id, page: 1)
        let storedTools = stored.compactMap { e -> InkTool? in if case .stroke(let s, _) = e.content { return s.tool } else { return nil } }
        XCTAssertEqual(storedTools.map(\.rawValue), tools, "one stroke per tool, in order")
        for e in stored { XCTAssertGreaterThan(e.bounds.w, 200, "the stroke follows the drag") }
        // The keyboard shortcuts pick the tools too (B F P M H E L T); the canvas has the focus after drawing.
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.element(AccessibilityID.tool("eraser")).isSelected || self.app.radioButtons["Trazo"].exists },
                      "E did not pick the eraser")
        let before = try cli.strokeBlobs(nb.id, page: 1)
        XCTAssertEqual(before.count, 5)
        relaunch(notebook: nb.id)
        XCTAssertTrue(page(1).waitForExistence(timeout: 20))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = try cli.strokeBlobs(nb.id, page: 1)
        XCTAssertEqual(after, before, "point blobs are byte-equal after relaunch")
    }

    /// CA5: stroke eraser, precise eraser (splits), lasso (tap, rectangle) to move, recolor, duplicate, delete,
    /// copy/paste to another page; each undoable as one step.
    func test_CA5_erasersAndLasso() throws {
        var a: Element!, b: Element!
        let nb = try openSeeded(pages: 2) { nb in
            a = try self.library.addStroke(nb.id, from: (100, 150), to: (450, 150), width: 4)
            b = try self.library.addStroke(nb.id, from: (100, 300), to: (450, 300), width: 4)
            _ = try self.library.addStroke(nb.id, from: (100, 450), to: (450, 450), width: 4)
        }
        // Stroke eraser: a swipe across the first stroke removes it whole.
        selectTool("eraser")
        app.radioButtons["Trazo"].firstMatch.click()
        drag(from: (270, 120), to: (280, 180))
        var els = waitForElements(nb.id, count: 2)
        XCTAssertFalse(els.contains { $0.id == a.id })
        app.typeKey("z", modifierFlags: .command)
        waitForElements(nb.id, count: 3)

        // Precise eraser: cuts the second stroke in two.
        app.radioButtons["Preciso"].firstMatch.click()
        drag(from: (270, 270), to: (275, 330))
        els = waitForElements(nb.id, count: 4)
        XCTAssertFalse(els.contains { $0.id == b.id }, "the cut stroke was replaced by its pieces")
        app.typeKey("z", modifierFlags: .command)
        waitForElements(nb.id, count: 3)

        // Lasso, rectangle: selects the first two strokes, then moves them.
        selectTool("lasso")
        app.radioButtons["Rectangular"].firstMatch.click()
        drag(from: (60, 100), to: (500, 350))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "no selection menu")
        let start = try library.elements(nb.id, page: 1).first { $0.id == a.id }!.bounds
        drag(from: (275, 150), to: (275, 200), hold: 0.3)
        XCTAssertTrue(waitUntil {
            ((try? self.library.elements(nb.id, page: 1))?.first { $0.id == a.id }?.bounds.y ?? 0) > start.y + 30
        }, "the selection did not move")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitUntil {
            abs(((try? self.library.elements(nb.id, page: 1))?.first { $0.id == a.id }?.bounds.y ?? 0) - start.y) < 0.5
        }, "undo did not put it back")

        // Duplicate, recolor, delete — the selection menu.
        drag(from: (60, 100), to: (500, 350))
        click(AccessibilityID.selectionAction("duplicate"))
        waitForElements(nb.id, count: 5)
        app.typeKey("z", modifierFlags: .command)
        waitForElements(nb.id, count: 3)
        drag(from: (60, 100), to: (500, 350))
        click(AccessibilityID.selectionAction("color"))
        click(AccessibilityID.paletteColor(4))
        XCTAssertTrue(waitUntil {
            let s = (try? self.library.elements(nb.id, page: 1))?.first { $0.id == a.id }
            if case .stroke(let style, _) = s?.content { return style.color != "#1C1C1EFF" } else { return false }
        }, "not recolored")
        app.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        waitForElements(nb.id, count: 1)
        app.typeKey("z", modifierFlags: .command)
        waitForElements(nb.id, count: 3)

        // Copy, then paste on page 2.
        drag(from: (60, 100), to: (500, 350))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout))
        app.typeKey("c", modifierFlags: .command)
        click(AccessibilityID.thumbnail(2))
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 2") })
        app.typeKey("v", modifierFlags: .command)
        waitForElements(nb.id, page: 2, count: 2)
    }

    /// CA7: typed text with Markdown, math typeset offline, TeX errors shown.
    func test_CA7_markdownTextAndMath() throws {
        let nb = try openSeeded()
        selectTool("text")
        pagePoint(1, 80, 120).click()
        let editor = element(AccessibilityID.textEditor)
        XCTAssertTrue(editor.waitForExistence(timeout: uiTimeout), "no text editor")
        editor.typeText("# Hola **mundo**\n\nEnergía: $E = mc^2$")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        let els = waitForElements(nb.id, count: 1)
        guard case .text(let data) = els[0].content else { return XCTFail("not a text box") }
        XCTAssertEqual(data.markdown, "# Hola **mundo**\n\nEnergía: $E = mc^2$")
        XCTAssertEqual(data.math.count, 1, "the formula was typeset")
        XCTAssertGreaterThan(data.frame.h, 40)

        // A broken formula shows MathJax's message while typing.
        pagePoint(1, 80, 400).click()
        XCTAssertTrue(editor.waitForExistence(timeout: uiTimeout))
        editor.typeText("$\\frac{a$")
        let error = element("text.mathError")
        XCTAssertTrue(error.waitForExistence(timeout: uiTimeout), "no TeX error shown")
        XCTAssertFalse(axText(error).isEmpty)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        waitForElements(nb.id, count: 2)
        app.typeKey("z", modifierFlags: .command)
        waitForElements(nb.id, count: 1)
    }

    /// CA8: images insert, move, rotate, crop; persist; travel inside `.libreta`.
    func test_CA8_imagesInsertMoveRotateCropAndExport() throws {
        let png = try library.writePNG("foto.png", width: 800, height: 600)
        let nb = try library.makeNotebook("Fotos")
        openNotebookId = nb.id
        launch(notebook: nb.id, open: [png])
        click(AccessibilityID.tool("image"))
        var els = waitForElements(nb.id, count: 1)
        guard case .image(let img0) = els[0].content else { return XCTFail("not an image") }
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "the image is not selected")

        // Move it by dragging.
        let c = img0.frame.center
        drag(from: (c.x, c.y), to: (c.x + 40, c.y + 60), hold: 0.3)
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = (try? self.library.elements(nb.id, page: 1))?.first?.content else { return false }
            return img.frame.center.y > c.y + 40
        }, "the image did not move")

        click(AccessibilityID.selectionAction("rotate"))
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = (try? self.library.elements(nb.id, page: 1))?.first?.content else { return false }
            return abs(img.rotation - 90) < 0.5
        }, "not rotated")

        click(AccessibilityID.selectionAction("crop"))
        let slider = element(AccessibilityID.cropInset("left"))
        XCTAssertTrue(slider.waitForExistence(timeout: uiTimeout))
        slider.adjust(toNormalizedSliderPosition: 0.25)
        click(AccessibilityID.cropApply)
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = (try? self.library.elements(nb.id, page: 1))?.first?.content else { return false }
            return (img.crop?.x ?? 0) > 100
        }, "not cropped")

        // Persisted (another launch shows the same element) and exported inside .libreta with its asset.
        relaunch(notebook: nb.id)
        els = waitForElements(nb.id, count: 1)
        click(AccessibilityID.editorExport)
        menuItem("Exportar libreta (.libreta)…").click()
        let file = library.exports.appendingPathComponent("Fotos.libreta")
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: file.path) }, "no .libreta exported")
        let other = try LibretaStore(location: LibraryLocation(root: library.root.appendingPathComponent("other")))
        let imported = try other.importNotebook(try Data(contentsOf: file))
        let page = try other.pages(notebookId: imported.notebook.id)[0]
        let importedImage = try other.elements(pageId: page.id).first
        guard case .image(let copy)? = importedImage?.content else { return XCTFail("no image in the import") }
        XCTAssertNotNil(try other.asset(copy.assetId), "the asset travels inside .libreta")
        XCTAssertEqual(copy.crop, { if case .image(let i) = els[0].content { return i.crop } else { return nil } }())
    }

    /// CA9: a 100-page PDF imports in < 10 s, is annotated, and exports with vector annotations and selectable text.
    func test_CA9_pdfImportAnnotateExport() throws {
        let pdf = try library.writePDF("Apuntes de clase.pdf", pages: 100)
        app.launchEnvironment["LIBRETA_UI_TEST_OPEN"] = pdf.path
        launch(open: [pdf])
        click(AccessibilityID.libraryNew)
        let started = Date()
        menuItem("Importar PDF…").click()
        var imported: Notebook?
        XCTAssertTrue(waitUntil(timeout: 15) {
            imported = (try? self.library.store.notebooks(.all))?.first?.notebook
            return imported != nil
        }, "the PDF was not imported")
        let nb = try XCTUnwrap(imported)
        let seconds = Date().timeIntervalSince(started)
        XCTAssertLessThan(seconds, 10, "100-page PDF import took \(seconds) s")
        XCTAssertEqual(try library.pages(nb.id).count, 100)
        openNotebookId = nb.id
        click(AccessibilityID.notebook(nb.id))
        XCTAssertTrue(page(1).waitForExistence(timeout: 20))
        selectTool("ballpoint")
        drag(from: (100, 300), to: (450, 340))
        waitForElements(nb.id, count: 1)

        click(AccessibilityID.editorExport)
        menuItem("Exportar PDF…").click()
        let exported = library.exports.appendingPathComponent("\(nb.title).pdf")
        // Round 4: exported in the background, with a progress banner; the file appears only when complete.
        XCTAssertTrue(waitUntil(timeout: 30) { FileManager.default.fileExists(atPath: exported.path) }, "no PDF exported")
        XCTAssertTrue(waitUntil(timeout: 10) { !self.element(AccessibilityID.exportProgress).exists }, "the progress banner stays")
        let doc = try XCTUnwrap(PDFDocument(url: exported))
        XCTAssertEqual(doc.pageCount, 100)
        XCTAssertTrue(doc.page(at: 0)?.string?.contains("fotosíntesis") == true, "the PDF text stays selectable")
        XCTAssertEqual(PDFInspection.imageXObjects(in: exported, page: 1), 0, "annotations are vectors, not images")
    }

    /// CA6: draw a stroke and keep the pen still for 0.5 s at its end: it becomes a clean fitted shape (here a
    /// line, snapped horizontal within 3°), stored with its `shape` and kept by one undo step.
    func test_CA6_drawAndHoldSnapsToAShape() throws {
        let nb = try openSeeded()
        selectTool("ballpoint")
        let start = pagePoint(1, 100, 300)
        let end = pagePoint(1, 420, 310)
        // Press, drag (wobbly mouse path, 1.8° off horizontal), then hold still 1 s before releasing.
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 1.0)
        let stored = waitForElements(nb.id, count: 1)
        guard case .stroke(let style, let blob) = try XCTUnwrap(stored.first).content else { return XCTFail("not a stroke") }
        XCTAssertEqual(style.shape?.kind, ShapeKind.line.rawValue, "draw-and-hold did not snap to a line")
        let pts = try StrokeBlob.decode(blob).points
        let first = try XCTUnwrap(pts.first), last = try XCTUnwrap(pts.last)
        XCTAssertEqual(first.y, last.y, accuracy: 0.05, "a near-horizontal line snaps horizontal")
        XCTAssertGreaterThan(last.x - first.x, 250)

        // Without the hold the same drag stays freehand ink.
        drag(from: (100, 400), to: (420, 410))
        let both = waitForElements(nb.id, count: 2)
        guard case .stroke(let free, _) = both[1].content else { return XCTFail("not a stroke") }
        XCTAssertNil(free.shape, "a drag without the hold is not snapped")
    }

    /// Thumbnails sidebar: ⌘-click selects several pages, the context menu acts on all of them (one undo step), and
    /// dragging a thumbnail onto another moves that page before it.
    func test_thumbnailsMultiSelectionAndDragReorder() throws {
        let nb = try openSeeded(pages: 4) { nb in
            // Page k carries k strokes, so pages can be told apart after moving.
            for page in 1...4 {
                for k in 0..<page { try self.library.addStroke(nb.id, page: page, from: (60, 80 + Double(k) * 40), to: (300, 90 + Double(k) * 40)) }
            }
        }
        func strokeCounts() -> [Int] {
            ((try? library.pages(nb.id)) ?? []).map { ((try? library.store.elements(pageId: $0.id)) ?? []).count }
        }
        XCTAssertTrue(element(AccessibilityID.thumbnail(4)).waitForExistence(timeout: uiTimeout), "thumbnails not shown")
        // Round 4: the «Portada» tile tops the thumbnails, as on iPad; clicking it opens «Cambiar portada».
        let cover = element(AccessibilityID.thumbnailCover)
        XCTAssertTrue(cover.exists, "no «Portada» tile")
        XCTAssertLessThan(cover.frame.minY, element(AccessibilityID.thumbnail(1)).frame.minY)
        cover.click()
        let apply = app.buttons["Aplicar"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: uiTimeout), "«Cambiar portada» did not open")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil { !apply.exists }, "the sheet did not close")
        XCUIElement.perform(withKeyModifiers: .command) {
            element(AccessibilityID.thumbnail(2)).click()
            element(AccessibilityID.thumbnail(3)).click()
        }
        XCTAssertTrue(waitUntil { self.element(AccessibilityID.thumbnail(3)).label.contains("seleccionada") },
                      "⌘-click did not select: \(element(AccessibilityID.thumbnail(3)).label)")
        element(AccessibilityID.thumbnail(3)).rightClick()
        let delete = menuItem("Eliminar 3 páginas")
        XCTAssertTrue(delete.waitForExistence(timeout: uiTimeout), "the menu does not act on the selected pages")
        delete.click()
        XCTAssertTrue(waitUntil { strokeCounts() == [4] }, "pages left: \(strokeCounts())")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitUntil { strokeCounts() == [1, 2, 3, 4] }, "one undo restores the pages: \(strokeCounts())")

        // Drag page 3 onto page 1: it goes first.
        let from = element(AccessibilityID.thumbnail(3)), to = element(AccessibilityID.thumbnail(1))
        XCTAssertTrue(waitUntil { from.isHittable && to.isHittable })
        from.press(forDuration: 0.6, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertTrue(waitUntil { strokeCounts() == [3, 1, 2, 4] }, "drag reorder: \(strokeCounts())")
    }

    /// Lasso «drag a selection onto another page (thumbnail or scroll)». Finding (round 4): thumbnails took only page
    /// reordering and the canvas never scrolled while a selection was dragged, so moving it to another page needed
    /// zooming out or Cortar / Pegar.
    func test_selectionDropsOnAThumbnailAndAutoScrolls() throws {
        var a: Element!
        let nb = try openSeeded(pages: 3) { nb in
            a = try self.library.addStroke(nb.id, from: (150, 200), to: (450, 200), width: 4)
        }
        XCTAssertTrue(element(AccessibilityID.thumbnail(3)).waitForExistence(timeout: uiTimeout), "thumbnails not shown")
        selectTool("lasso")
        app.radioButtons["Rectangular"].firstMatch.click()
        drag(from: (100, 150), to: (500, 250))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "no selection menu")

        // Onto page 3's thumbnail: the stroke moves there, same place, one undo step.
        pagePoint(1, 300, 200).press(forDuration: 0.3, thenDragTo: element(AccessibilityID.thumbnail(3)).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                                     withVelocity: .slow, thenHoldForDuration: 0.4)
        let moved = waitForElements(nb.id, page: 3, count: 1)
        waitForElements(nb.id, page: 1, count: 0)
        XCTAssertEqual(moved.first?.id, a.id)
        XCTAssertEqual(moved.first?.bounds ?? .zero, a.bounds, "same place on the other page")
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 3") },
                      "the canvas went to page 3")
        app.typeKey("z", modifierFlags: .command)
        waitForElements(nb.id, page: 1, count: 1)
        waitForElements(nb.id, page: 3, count: 0)

        // Held at the canvas's bottom edge, the canvas scrolls and the selection is carried to page 2.
        click(AccessibilityID.thumbnail(1))
        drag(from: (100, 150), to: (500, 250))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "no selection menu")
        // (The canvas runs to the window's bottom edge; the document view is taller than the window.)
        let edge = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.99))
        pagePoint(1, 300, 200).press(forDuration: 0.3, thenDragTo: edge, withVelocity: .default, thenHoldForDuration: 0.8)
        XCTAssertTrue(waitUntil {
            let later = ((try? self.library.elements(nb.id, page: 2)) ?? []).count + ((try? self.library.elements(nb.id, page: 3)) ?? []).count
            return ((try? self.library.elements(nb.id, page: 1)) ?? []).isEmpty && later == 1
        }, "the selection was not carried to a later page by scrolling")
    }

    /// «Mano» (docs/SPEC.md "UI", user request: "no puedes navegar un PDF con el lápiz"): the first tool; with it a
    /// drag only scrolls (nothing is created, selected or typed), ⌘-scroll still zooms, and a pen draws again once
    /// picked. Space (a temporary hand) gives the pen back when released.
    func test_handToolOnlyScrollsAndZooms() throws {
        let nb = try openSeeded(pages: 3) { nb in
            _ = try self.library.addText(nb.id, "Hola mundo", at: (100, 100))
        }
        func total() -> Int { (1...3).reduce(0) { $0 + (((try? self.library.elements(nb.id, page: $1)) ?? []).count) } }
        let hand = element(AccessibilityID.tool("hand"))
        XCTAssertTrue(hand.waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(hand.label, "Mano: desplazar y ampliar")
        XCTAssertLessThan(hand.frame.midX, element(AccessibilityID.tool("ballpoint")).frame.minX, "«Mano» comes first")
        selectTool("hand")
        XCTAssertTrue(waitUntil { hand.isSelected }, "«Mano» is not selected")

        // A click on the text box neither selects it nor starts typing.
        pagePoint(1, 120, 110).click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertFalse(element(AccessibilityID.selectionMenu).exists, "the hand selected the text box")
        XCTAssertFalse(element(AccessibilityID.textEditor).exists, "the hand started typing")

        // A drag scrolls the pages and creates nothing.
        let window = app.windows.firstMatch
        func windowPoint(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        var top = page(1).frame.minY
        windowPoint(0.6, 0.85).press(forDuration: 0.05, thenDragTo: windowPoint(0.55, 0.35), withVelocity: .default,
                                     thenHoldForDuration: 0)
        XCTAssertTrue(waitUntil { self.page(1).frame.minY < top - 150 }, "the hand drag did not scroll (\(top) → \(page(1).frame.minY))")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertEqual(total(), 1, "the hand drag created an element")
        XCTAssertFalse(element(AccessibilityID.selectionMenu).exists)
        top = page(1).frame.minY
        windowPoint(0.6, 0.35).press(forDuration: 0.05, thenDragTo: windowPoint(0.6, 0.6), withVelocity: .default,
                                     thenHoldForDuration: 0)
        XCTAssertTrue(waitUntil { self.page(1).frame.minY > top + 100 }, "the hand drag did not scroll back up")

        // ⌘-scroll (like a pinch) zooms with the hand.
        let zoom = element(AccessibilityID.zoomLabel)
        let before = axText(zoom)
        // (On the canvas element: a scroll over the window does not reach the scroll view.)
        let canvas = element(AccessibilityID.canvas)
        XCUIElement.perform(withKeyModifiers: .command) { canvas.scroll(byDeltaX: 0, deltaY: 30) }
        XCTAssertTrue(waitUntil { self.axText(zoom) != before }, "⌘-scroll did not zoom with the hand (\(before))")
        XCTAssertTrue(hand.isSelected)
        XCTAssertEqual(total(), 1)

        // A pen draws again.
        selectTool("ballpoint")
        click(AccessibilityID.thumbnail(1))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        drag(from: (100, 300), to: (420, 330))
        waitForElements(nb.id, page: 1, count: 2)

        // Space pressed and released: the temporary hand ends with the key (never stuck on «Mano»). Holding Space
        // while dragging needs a HID key event the sandboxed runner may not post (CGPreflightPostEventAccess is
        // false): the hold is covered by HandToolTests (ToolState) and docs/APP_NOTES.md "Manual checks".
        app.typeKey(" ", modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(element(AccessibilityID.tool("ballpoint")).isSelected, "Space left the hand on")
        XCTAssertFalse(hand.isSelected)
        drag(from: (100, 200), to: (420, 230))
        waitForElements(nb.id, page: 1, count: 3)
    }

    /// CA11: changing the paper of a page and of the whole notebook keeps the content in place.
    func test_CA11_changePaperKeepsContentInPlace() throws {
        var stroke: Element!
        let nb = try openSeeded(pages: 2) { nb in
            stroke = try self.library.addStroke(nb.id, from: (100, 200), to: (400, 260))
        }
        click(AccessibilityID.editorMore)
        menuItem("Cambiar papel…").click()
        XCTAssertTrue(element(AccessibilityID.paperSheet).waitForExistence(timeout: uiTimeout))
        click(AccessibilityID.paperTemplate("dots"))
        click(AccessibilityID.paperColorOption("black"))
        click(AccessibilityID.paperApply)
        XCTAssertTrue(waitUntil {
            let pages = (try? self.library.pages(nb.id)) ?? []
            return pages.first?.paper.template == .dots && pages.first?.paper.color == .black && pages.last?.paper.template != .dots
        }, "page 1 did not change alone")

        click(AccessibilityID.editorMore)
        menuItem("Cambiar papel…").click()
        click(AccessibilityID.paperTemplate("grid-10"))
        click(AccessibilityID.paperColorOption("white"))
        app.radioButtons["Toda la libreta"].firstMatch.click()
        click(AccessibilityID.paperApply)
        XCTAssertTrue(waitUntil {
            ((try? self.library.pages(nb.id)) ?? []).allSatisfy { $0.paper.template == .grid10 && $0.paper.color == .white }
        }, "the whole notebook did not change")
        let after = try XCTUnwrap(try library.elements(nb.id, page: 1).first)
        XCTAssertEqual(after.bounds, stroke.bounds, "the content did not move")
        XCTAssertEqual(after.content, stroke.content)
    }
}

/// Counts image XObjects drawn by a PDF page (forms included), to tell vector annotations from rasterized ones.
enum PDFInspection {
    static func imageXObjects(in url: URL, page number: Int) -> Int {
        guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: number), let dict = page.dictionary else { return -1 }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources else { return 0 }
        return count(resources, depth: 0)
    }

    private static func count(_ resources: CGPDFDictionaryRef, depth: Int) -> Int {
        guard depth < 6 else { return 0 }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return 0 }
        final class Box { var n = 0; var depth = 0 }
        let box = Box()
        box.depth = depth
        CGPDFDictionaryApplyBlock(xobjects, { _, object, info in
            let box = Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue()
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream) else { return true }
            var subtype: UnsafePointer<Int8>?
            if CGPDFDictionaryGetName(d, "Subtype", &subtype), let subtype {
                let name = String(cString: subtype)
                if name == "Image" { box.n += 1 }
                if name == "Form" {
                    var inner: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(d, "Resources", &inner), let inner { box.n += PDFInspection.count(inner, depth: box.depth + 1) }
                }
            }
            return true
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.n
    }
}
