import LibretaCore
import XCTest

/// Editor acceptance criteria on iPad (docs/SPEC.md CA2, CA4, CA5, CA7, CA8, CA11), with finger touches on the
/// simulator (no Pencil there: Pencil pressure, tilt and roll are covered by LibretaPadTests' recorded samples).
final class EditorPadUITests: PadUITestCase {
    private func openSeeded(_ title: String = "Apuntes", pages: Int = 1, fingerDrawing: Bool = true, pencilSeen: Bool = false,
                            open: [URL] = [], seed: (Notebook) throws -> Void = { _ in }) throws -> Notebook {
        let nb = try makeNotebook(title, pages: pages)
        try seed(nb)
        launch(notebook: nb.id, open: open, fingerDrawing: fingerDrawing, pencilSeen: pencilSeen)
        fitPage()
        return nb
    }

    private func undo() { tap(AccessibilityID.editorUndo) }
    private func redo() { tap(AccessibilityID.editorRedo) }

    // MARK: CA2

    /// CA2: the five pens draw; after relaunch the strokes are identical (point blobs byte-equal).
    func test_CA2_fiveToolsDrawAndStrokesSurviveRelaunch() throws {
        let nb = try openSeeded()
        let tools = ["ballpoint", "fountain", "pencil", "marker", "highlighter"]
        for (i, tool) in tools.enumerated() {
            selectTool(tool)
            let y = 120.0 + Double(i) * 80
            drag(from: (80, y), to: (420, y + 30))
            waitForElements(nb.id, count: i + 1)
        }
        let stored = elements(nb.id)
        let storedTools = stored.compactMap { e -> String? in if case .stroke(let s, _) = e.content { return s.tool.rawValue } else { return nil } }
        XCTAssertEqual(storedTools, tools, "one stroke per tool, in order")
        for e in stored { XCTAssertGreaterThan(e.bounds.w, 200, "the stroke follows the finger") }
        let before = strokeBlobs(nb.id)
        relaunch(notebook: nb.id)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(strokeBlobs(nb.id), before, "point blobs are byte-equal after relaunch")
    }

    // MARK: CA6

    /// CA6 on iPad (round 4: only the Mac had a test): draw, then hold still 1 s before lifting → a clean line;
    /// the same stroke without the hold stays freehand.
    func test_CA6_drawAndHoldSnapsToAShape() throws {
        let nb = try openSeeded()
        selectTool("ballpoint")
        pagePoint(1, 100, 300).press(forDuration: 0.05, thenDragTo: pagePoint(1, 420, 310), withVelocity: 600,
                                     thenHoldForDuration: 1.0)
        let stored = waitForElements(nb.id, count: 1)
        guard case .stroke(let style, let blob) = try XCTUnwrap(stored.first).content else { return XCTFail("not a stroke") }
        XCTAssertEqual(style.shape?.kind, ShapeKind.line.rawValue, "draw-and-hold did not snap to a line")
        let pts = try StrokeBlob.decode(blob).points
        let first = try XCTUnwrap(pts.first), last = try XCTUnwrap(pts.last)
        XCTAssertEqual(first.y, last.y, accuracy: 0.05, "a near-horizontal line snaps horizontal")
        XCTAssertGreaterThan(last.x - first.x, 250)

        drag(from: (100, 450), to: (420, 460))
        let both = waitForElements(nb.id, count: 2)
        guard case .stroke(let free, _) = both[1].content else { return XCTFail("not a stroke") }
        XCTAssertNil(free.shape, "a stroke without the hold is not snapped")
    }

    // MARK: CA4

    /// CA4: once a Pencil was seen, a finger never inks: one finger scrolls, two pinch-zoom; «Dibujar con el dedo»
    /// lets it draw again; two-finger tap undoes, three-finger tap redoes.
    func test_CA4_palmRejectionFingersPanAndZoom() throws {
        let nb = try openSeeded(pages: 3, fingerDrawing: false, pencilSeen: true)
        let hint = element(AccessibilityID.inputHint)
        XCTAssertTrue(hint.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(axText(hint).hasPrefix("Solo el Pencil dibuja"), axText(hint))

        // Two fingers zoom (the whole page 1 is on screen).
        let zoom = element(AccessibilityID.zoomLabel)
        let before = axText(zoom)
        // (XCUITest's pinch-out barely moves on the simulator; a pinch-in is reliable.)
        page(1).pinch(withScale: 0.5, velocity: -1)
        XCTAssertTrue(waitUntil { self.axText(zoom) != before }, "pinch did not zoom (\(before))")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(elements(nb.id).count, 0, "the pinch inked")

        // A finger drag does not ink: it scrolls.
        let top = page(1).frame.minY
        canvasPoint(0.5, 0.8).press(forDuration: 0.05, thenDragTo: canvasPoint(0.5, 0.2), withVelocity: 600, thenHoldForDuration: 0)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(elements(nb.id).count, 0, "a finger inked in Pencil-only mode")
        XCTAssertLessThan(page(1).frame.minY, top - 100, "one finger did not scroll")

        // «Dibujar con el dedo»: the finger draws again; two-finger tap = undo, three-finger tap = redo.
        moreMenu("Dibujar con el dedo")
        XCTAssertTrue(waitUntil { self.axText(hint).hasPrefix("El dedo también dibuja") }, axText(hint))
        tap(AccessibilityID.thumbnail(1))
        fitPage()
        drag(from: (100, 200), to: (400, 260))
        waitForElements(nb.id, count: 1)
        // (Multi-finger taps on a page: XCUITest cannot place them on the whole scroll view in landscape.)
        page(1).tap(withNumberOfTaps: 1, numberOfTouches: 2)
        waitForElements(nb.id, count: 0)
        page(1).tap(withNumberOfTaps: 1, numberOfTouches: 3)
        waitForElements(nb.id, count: 1)
    }

    // MARK: Mano

    /// «Mano» (docs/SPEC.md "UI", user request: "no puedes navegar un PDF con el lápiz"): the first tool; with it the
    /// touch that draws (here a finger in «Dibujar con el dedo», the same input path as the Pencil) only scrolls —
    /// nothing is created, selected or typed —, pinch zooms, and a pen draws again once picked.
    func test_handToolOnlyScrollsAndZooms() throws {
        let nb = try openSeeded(pages: 3) { nb in
            _ = try self.addText(nb.id, "Hola mundo", at: (100, 100))
        }
        let hand = element(AccessibilityID.tool("hand"))
        XCTAssertTrue(hand.waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(hand.label, "Mano: desplazar y ampliar")
        XCTAssertLessThan(hand.frame.midX, element(AccessibilityID.tool("ballpoint")).frame.minX, "«Mano» comes first")
        selectTool("hand")
        XCTAssertTrue(waitUntil { hand.isSelected }, "«Mano» is not selected")

        // A tap on the text box neither selects it nor starts typing.
        pagePoint(1, 120, 110).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(element(AccessibilityID.selectionMenu).exists, "the hand selected the text box")
        XCTAssertFalse(app.textViews[AccessibilityID.textEditor].exists, "the hand started typing")

        // Pinch zooms.
        let zoom = element(AccessibilityID.zoomLabel)
        let before = axText(zoom)
        page(1).pinch(withScale: 0.5, velocity: -1)
        XCTAssertTrue(waitUntil { self.axText(zoom) != before }, "pinch did not zoom with the hand (\(before))")
        fitPage()

        // A one-touch drag scrolls (with a pen it would ink: fingers draw here) and creates nothing.
        let top = page(1).frame.minY
        canvasPoint(0.5, 0.8).press(forDuration: 0.05, thenDragTo: canvasPoint(0.45, 0.2), withVelocity: 600, thenHoldForDuration: 0)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertLessThan(page(1).frame.minY, top - 100, "the hand drag did not scroll")
        XCTAssertEqual(elements(nb.id).count, 1, "the hand drag created an element")
        XCTAssertEqual(elements(nb.id, page: 2).count, 0)
        XCTAssertFalse(element(AccessibilityID.selectionMenu).exists)
        XCTAssertTrue(hand.isSelected)

        // A pen draws again.
        selectTool("ballpoint")
        tap(AccessibilityID.thumbnail(1))
        fitPage()
        drag(from: (100, 300), to: (400, 330))
        waitForElements(nb.id, count: 2)
    }

    // MARK: CA5

    /// CA5: stroke eraser, precise eraser (splits), lasso (rectangle, tap) to move, recolor, duplicate, delete,
    /// copy/paste to another page; each undoable as one step.
    func test_CA5_erasersAndLasso() throws {
        var a: Element!, b: Element!
        let nb = try openSeeded(pages: 2) { nb in
            a = try self.addStroke(nb.id, from: (100, 150), to: (450, 150), width: 4)
            b = try self.addStroke(nb.id, from: (100, 300), to: (450, 300), width: 4)
            _ = try self.addStroke(nb.id, from: (100, 450), to: (450, 450), width: 4)
        }
        // Stroke eraser: a swipe across the first stroke removes it whole.
        selectTool("eraser")
        tapButton("Trazo")
        drag(from: (270, 110), to: (280, 190))
        var els = waitForElements(nb.id, count: 2)
        XCTAssertFalse(els.contains { $0.id == a.id })
        undo()
        waitForElements(nb.id, count: 3)

        // Precise eraser: cuts the second stroke in two.
        tapButton("Preciso")
        drag(from: (270, 260), to: (275, 340))
        els = waitForElements(nb.id, count: 4)
        XCTAssertFalse(els.contains { $0.id == b.id }, "the cut stroke was replaced by its pieces")
        undo()
        waitForElements(nb.id, count: 3)

        // Lasso, rectangle: selects the first two strokes, then moves them by dragging the selection.
        selectTool("lasso")
        tapButton("Rectangular")
        drag(from: (60, 100), to: (500, 350))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "no selection menu")
        let start = try XCTUnwrap(elements(nb.id).first { $0.id == a.id }).bounds
        drag(from: (275, 220), to: (275, 290), hold: 0.2)
        XCTAssertTrue(waitUntil {
            (self.elements(nb.id).first { $0.id == a.id }?.bounds.y ?? 0) > start.y + 40
        }, "the selection did not move")
        undo()
        XCTAssertTrue(waitUntil { abs((self.elements(nb.id).first { $0.id == a.id }?.bounds.y ?? 0) - start.y) < 0.5 },
                      "undo did not put it back")

        // Duplicate, recolor, delete — the selection menu.
        drag(from: (60, 100), to: (500, 350))
        tap(AccessibilityID.selectionAction("duplicate"))
        waitForElements(nb.id, count: 5)
        undo()
        waitForElements(nb.id, count: 3)
        drag(from: (60, 100), to: (500, 350))
        tap(AccessibilityID.selectionAction("color"))
        tap(AccessibilityID.paletteColor(4))
        XCTAssertTrue(waitUntil {
            if case .stroke(let style, _)? = self.elements(nb.id).first(where: { $0.id == a.id })?.content { return style.color != "#1C1C1EFF" }
            return false
        }, "not recolored")
        tap(AccessibilityID.selectionAction("delete"))
        waitForElements(nb.id, count: 1)
        undo()
        waitForElements(nb.id, count: 3)

        // A tap with the lasso selects one stroke; copy it, paste it on page 2.
        pagePoint(1, 300, 450).tap()
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "tap did not select")
        tap(AccessibilityID.selectionAction("copy"))
        tap(AccessibilityID.thumbnail(2))
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 2") })
        moreMenu("Pegar")
        waitForElements(nb.id, page: 2, count: 1)
        undo()
        waitForElements(nb.id, page: 2, count: 0)
    }

    /// CA5 «rotates» on iPad. Finding (round 4): the floating selection menu covered the rotate handle (its frame
    /// ended 28 pt above the box, the handle is ≈ 37 pt above), so a press on the handle went to the menu and a lasso
    /// selection of strokes, text or several kinds could not be rotated.
    func test_CA5_rotateHandleRotatesAMixedSelection() throws {
        let png = try writePNG("foto.png", width: 400, height: 300)
        var image: Element!, stroke: Element!
        let nb = try openSeeded("Girar") { nb in
            stroke = try self.addStroke(nb.id, from: (150, 380), to: (420, 380), width: 4)
            _ = try self.addText(nb.id, "Texto", at: (160, 420))
            let asset = try self.store.importImage(fileURL: png)
            let pageId = try self.store.pages(notebookId: nb.id)[0].id
            image = try self.store.addElements([.image(ImageData(frame: Rect(x: 200, y: 480, w: 160, h: 120), assetId: asset.id))],
                                               pageId: pageId)[0]
        }
        selectTool("lasso")
        tapButton("Rectangular")
        drag(from: (120, 340), to: (490, 650))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "no selection menu")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        // The rotate handle: `SelectionGeometry.rotateDistance` (26) / `PadCanvasView.handleScale` (0.7) screen points
        // above the selection box (the elements' bounds grown by 4 pt).
        let box = try XCTUnwrap(Lasso.selectionBounds(elements(nb.id))).outsetBy(4)
        let zoom = page(1).frame.width / pageSize(1).width
        let handle = (box.center.x, box.minY - 26 / (zoom * 0.7))
        XCTAssertFalse(element(AccessibilityID.selectionMenu).frame.contains(pagePoint(1, handle.0, handle.1).screenPoint),
                       "the menu covers the rotate handle")
        // Drag it a quarter turn clockwise around the box's center.
        let r = box.center.y - handle.1
        pagePoint(1, handle.0, handle.1).press(forDuration: 0.2, thenDragTo: pagePoint(1, box.center.x + r, box.center.y),
                                               withVelocity: 300, thenHoldForDuration: 0.1)
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = self.elements(nb.id).first(where: { $0.id == image.id })?.content else { return false }
            return abs(img.rotation - 90) < 6
        }, "the image was not rotated by the handle")
        let turned = try XCTUnwrap(elements(nb.id).first { $0.id == stroke.id })
        XCTAssertGreaterThan(turned.bounds.h, turned.bounds.w, "the horizontal stroke is vertical now")
        // One undo step puts everything back.
        tap(AccessibilityID.editorUndo)
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = self.elements(nb.id).first(where: { $0.id == image.id })?.content else { return false }
            return img.rotation == 0 && self.elements(nb.id).first(where: { $0.id == stroke.id })?.bounds == stroke.bounds
        }, "undo did not restore the selection")
    }

    /// Lasso «drag a selection onto another page (thumbnail or scroll)» on iPad (round 4 finding): the rail's
    /// thumbnails take a dragged selection.
    func test_selectionDropsOnAThumbnail() throws {
        var a: Element!
        let nb = try openSeeded(pages: 3) { nb in
            a = try self.addStroke(nb.id, from: (150, 200), to: (450, 200), width: 4)
        }
        XCTAssertTrue(element(AccessibilityID.thumbnail(3)).waitForExistence(timeout: uiTimeout), "thumbnails not shown")
        selectTool("lasso")
        tapButton("Rectangular")
        drag(from: (100, 150), to: (500, 250))
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "no selection menu")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        pagePoint(1, 300, 200).press(forDuration: 0.3, thenDragTo: element(AccessibilityID.thumbnail(3)).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                                     withVelocity: 400, thenHoldForDuration: 0.4)
        let moved = waitForElements(nb.id, page: 3, count: 1)
        waitForElements(nb.id, page: 1, count: 0)
        XCTAssertEqual(moved.first?.id, a.id)
        XCTAssertEqual(moved.first?.bounds ?? .zero, a.bounds, "same place on the other page")
        tap(AccessibilityID.editorUndo)
        waitForElements(nb.id, page: 1, count: 1)
        waitForElements(nb.id, page: 3, count: 0)
    }

    // MARK: CA7

    /// CA7: keyboard text in a new box; Markdown with a formula typeset offline when committed; a TeX error shows
    /// its message while editing.
    func test_CA7_keyboardTextAndMath() throws {
        var formula: Element!
        let nb = try openSeeded { nb in
            formula = try self.addText(nb.id, "**Area** $x^2$", at: (72, 300))
            _ = try self.addText(nb.id, "Roto $\\frac{a$", at: (72, 500))
        }
        selectTool("text")
        pagePoint(1, 80, 120).tap()
        let editor = app.textViews[AccessibilityID.textEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: uiTimeout), "no text editor")
        _ = waitUntil(timeout: 5) { (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        editor.typeText("Hola mundo")
        finishTyping()
        let els = waitForElements(nb.id, count: 3)
        let typed = els.compactMap { e -> String? in if case .text(let d) = e.content, e.id != formula.id { return d.markdown } else { return nil } }
        XCTAssertTrue(typed.contains("Hola mundo"), "typed: \(typed)")

        // Edit the formula box: committing typesets it (offline MathJax).
        pagePoint(1, 100, 310).tap()
        XCTAssertTrue(editor.waitForExistence(timeout: uiTimeout))
        _ = waitUntil(timeout: 5) { (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        editor.typeText(" ok")
        finishTyping()
        XCTAssertTrue(waitUntil {
            if case .text(let d)? = self.elements(nb.id).first(where: { $0.id == formula.id })?.content {
                return d.markdown == "**Area** $x^2$ ok" && d.math.count == 1
            }
            return false
        }, "the formula box was not committed and typeset")

        // A broken formula shows MathJax's message.
        pagePoint(1, 100, 510).tap()
        let error = element("text.mathError")
        XCTAssertTrue(error.waitForExistence(timeout: uiTimeout), "no TeX error shown")
        XCTAssertFalse(axText(error).isEmpty)
        finishTyping()
        waitForElements(nb.id, count: 3)

        // Round 3: a box typed near the bottom of the fitted page (where text usually goes) stays above the keyboard
        // bar with its TeX error, and the zoom and hint chips step aside while typing.
        fitPage()
        selectTool("text")
        pagePoint(1, 100, 680).tap()
        XCTAssertTrue(editor.waitForExistence(timeout: uiTimeout), "no text editor near the bottom")
        _ = waitUntil(timeout: 5) { (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        editor.typeText("# Hola **mundo** $\\frac{a}{b}$ y $\\frac{1}{$ mal")
        XCTAssertTrue(error.waitForExistence(timeout: uiTimeout), "no TeX error near the bottom")
        let done = element(AccessibilityID.textDone)
        XCTAssertTrue(waitUntil {
            done.exists && error.frame.maxY <= done.frame.minY + 1 && editor.frame.maxY <= done.frame.minY + 1
        }, "the box (\(editor.frame)) or its TeX error (\(error.frame)) is under the keyboard bar (\(done.frame))")
        XCTAssertFalse(element(AccessibilityID.zoomLabel).exists, "the zoom chip sits on the box while typing")
        XCTAssertFalse(element(AccessibilityID.inputHint).exists, "the hint chip sits on the box while typing")
        finishTyping()
        waitForElements(nb.id, count: 4)
        XCTAssertTrue(element(AccessibilityID.zoomLabel).waitForExistence(timeout: uiTimeout), "the chips come back")
    }

    // MARK: CA8

    /// CA8: images insert (Archivos), move, rotate, crop; persist; travel inside `.libreta`.
    func test_CA8_imagesInsertMoveRotateCropAndExport() throws {
        let png = try writePNG("foto.png", width: 800, height: 600)
        let nb = try openSeeded("Fotos", open: [png])
        tap(AccessibilityID.tool("image"))
        tapButton("Archivos")
        var els = waitForElements(nb.id, count: 1)
        guard case .image(let img0) = els[0].content else { return XCTFail("not an image") }
        XCTAssertTrue(element(AccessibilityID.selectionMenu).waitForExistence(timeout: uiTimeout), "the image is not selected")

        let c = img0.frame.center
        drag(from: (c.x, c.y), to: (c.x + 40, c.y + 80), hold: 0.2)
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = self.elements(nb.id).first?.content else { return false }
            return img.frame.center.y > c.y + 40
        }, "the image did not move")

        tap(AccessibilityID.selectionAction("rotate"))
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = self.elements(nb.id).first?.content else { return false }
            return abs(img.rotation - 90) < 0.5
        }, "not rotated")

        tap(AccessibilityID.selectionAction("crop"))
        let slider = element(AccessibilityID.cropInset("left"))
        XCTAssertTrue(slider.waitForExistence(timeout: uiTimeout))
        slider.adjust(toNormalizedSliderPosition: 0.25)
        tap(AccessibilityID.cropApply)
        XCTAssertTrue(waitUntil {
            guard case .image(let img)? = self.elements(nb.id).first?.content else { return false }
            return (img.crop?.x ?? 0) > 100
        }, "not cropped")

        relaunch(notebook: nb.id)
        els = waitForElements(nb.id, count: 1)
        tap(AccessibilityID.editorExport)
        tapButton("Exportar libreta (.libreta)…")
        let file = exports.appendingPathComponent("Fotos.libreta")
        XCTAssertTrue(waitUntil(timeout: 15) { FileManager.default.fileExists(atPath: file.path) }, "no .libreta exported")
        let other = try LibretaStore(location: LibraryLocation(root: root.appendingPathComponent("other")))
        let imported = try other.importNotebook(try Data(contentsOf: file))
        let page = try other.pages(notebookId: imported.notebook.id)[0]
        guard case .image(let copy)? = try other.elements(pageId: page.id).first?.content else { return XCTFail("no image in the import") }
        XCTAssertNotNil(try other.asset(copy.assetId), "the asset travels inside .libreta")
        XCTAssertEqual(copy.crop, { if case .image(let i) = els[0].content { return i.crop } else { return nil } }())
    }

    // MARK: CA11

    /// CA11: changing the paper of a page and of the whole notebook keeps the content in place.
    func test_CA11_changePaperKeepsContentInPlace() throws {
        var stroke: Element!
        let nb = try openSeeded(pages: 2) { nb in
            stroke = try self.addStroke(nb.id, from: (100, 200), to: (400, 260))
        }
        moreMenu("Cambiar papel…")
        XCTAssertTrue(element(AccessibilityID.paperSheet).waitForExistence(timeout: uiTimeout))
        tap(AccessibilityID.paperTemplate("dots"))
        tap(AccessibilityID.paperColorOption("black"))
        tap(AccessibilityID.paperApply)
        XCTAssertTrue(waitUntil {
            let pages = (try? self.store.pages(notebookId: nb.id)) ?? []
            return pages.first?.paper.template == .dots && pages.first?.paper.color == .black && pages.last?.paper.template != .dots
        }, "page 1 did not change alone")

        moreMenu("Cambiar papel…")
        tap(AccessibilityID.paperTemplate("grid-10"))
        tap(AccessibilityID.paperColorOption("white"))
        tapButton("Toda la libreta")
        tap(AccessibilityID.paperApply)
        XCTAssertTrue(waitUntil {
            ((try? self.store.pages(notebookId: nb.id)) ?? []).allSatisfy { $0.paper.template == .grid10 && $0.paper.color == .white }
        }, "the whole notebook did not change")
        let after = try XCTUnwrap(elements(nb.id).first)
        XCTAssertEqual(after.bounds, stroke.bounds, "the content did not move")
        XCTAssertEqual(after.content, stroke.content)
    }
}
