package dev.lecturas.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Matrix
import android.graphics.Paint
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.widget.FrameLayout
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.graphics.Color as ComposeColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import dev.lecturas.core.Book
import dev.lecturas.core.Format
import dev.lecturas.core.LibretaPackages
import dev.lecturas.core.Locator
import dev.lecturas.core.NotesSheets
import dev.lecturas.core.Sheet
import dev.lecturas.core.SheetPaper
import dev.lecturas.core.SheetReference
import dev.lecturas.core.SheetSendState
import dev.lecturas.core.sheets
import dev.libreta.core.DisplayList
import dev.libreta.core.ElementContent
import dev.libreta.core.EraserMode
import dev.libreta.core.Eraser
import dev.libreta.core.IdGenerator
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkTool
import dev.libreta.core.OperationLog
import dev.libreta.core.PageRenderer
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.TextFont
import dev.libreta.core.TextMode
import dev.libreta.core.elements
import dev.libreta.core.page
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import java.time.ZoneId
import kotlin.math.max
import kotlin.math.min

/**
 * The sheet tools (docs/SPEC.md «Notes» Sheet tools; Lazo not on Android yet). [MANO] is only in the calco row (D35):
 * the pen drags the sheet (D36) and never writes. (Declared last: the stored ordinal of the others does not change.)
 */
enum class SheetTool(val label: String, val ink: InkTool?) {
    BOLIGRAFO("Bolígrafo", InkTool.BALLPOINT), LAPIZ("Lápiz", InkTool.PENCIL), RESALTADOR("Resaltador", InkTool.HIGHLIGHTER),
    GOMA("Goma", null), TEXTO("Texto", null), MANO("Mano", null),
}

/** Libreta's default ink favorites. */
val sheetColors = listOf("#1C1C1E", "#1F2A44", "#2B59C3", "#C8352E", "#2E7D4F", "#F4C842")

/**
 * The book's notes (docs/SPEC.md «Notes»): its sheets (pages of the notebook «Notas — <Título>» in the LibretaCore
 * store), the current one, the sheet tools, Panel / Calco and the operation log for undo.
 */
class NotesModel(val reader: ReaderModel) {
    private val lib = reader.lib
    private val prefs = LecturasApp.prefs(reader.context)
    private val io = reader.io
    private val session = IdGenerator.make()
    private var log: OperationLog? = null

    var expanded by mutableStateOf(false)
    var open by mutableStateOf(false)
        private set
    var calco by mutableStateOf(prefs.getBoolean("calco", false))
        private set
    var opacity by mutableFloatStateOf(prefs.getFloat("calcoOpacity", 0.62f))
    var widthFraction by mutableFloatStateOf(prefs.getFloat("notesWidth", 0.4f))
    var heightFraction by mutableFloatStateOf(prefs.getFloat("notesHeight", 0.5f).coerceIn(0.35f, 0.70f))
    var sheets by mutableStateOf<List<Sheet>>(emptyList())
        private set
    var current by mutableStateOf<Sheet?>(null)
        private set
    var display by mutableStateOf<DisplayList?>(null)
        private set
    var version by mutableIntStateOf(0)
        private set
    var tool by mutableStateOf(SheetTool.entries.getOrNull(prefs.getInt("sheetTool", 0))?.takeIf { it != SheetTool.MANO } ?: SheetTool.BOLIGRAFO)
    var color by mutableStateOf(prefs.getString("sheetColor", sheetColors[0]) ?: sheetColors[0])
    var caption by mutableStateOf("")
        private set
    var states by mutableStateOf<Map<String, SheetSendState>>(emptyMap())
        private set
    private var previousTool = SheetTool.BOLIGRAFO

    init {
        reload()
    }

    fun close() = flush()

    /** After a send (or back from Libreta): the captions and «Enviada» marks follow the store. */
    fun refreshSendState() {
        if (sheets.isEmpty() && current == null) return
        reload()
    }

    /** The reader knows when the calco is up (continuous scroll suspended, D35). */
    private fun syncCalco() {
        reader.calcoShown = open && calco
    }

    private var followed: Int? = null

    /**
     * The calco follows the page under it (D35): after a turn it shows that page's (chapter's) most recently edited
     * sheet, or a new «Liso» sheet that is discarded if it stays empty (the ghost calco, D34).
     */
    fun followPage() {
        if (!open || !calco) return
        val key = if (reader.isPdf) reader.page else (reader.epubLocator?.spine ?: -1)
        if (followed == key) return
        val first = followed == null
        followed = key
        if (first) return
        val c = current
        if (c != null && sheetIsFor(c)) return
        reader.scope.launch {
            val id = withContext(io) {
                runCatching {
                    c?.let { NotesSheets.discardIfEmpty(lib, it.pageId) }
                    val mine = lib.sheets(reader.bookId).filter { sheetIsFor(it) }
                    (mine.maxByOrNull { NotesSheets.lastEdited(lib, it.pageId) } ?: NotesSheets.createSheet(lib, reader.bookId, reference(), SheetPaper.LISO)).pageId
                }.getOrNull()
            }
            reload(id)
        }
    }

    private fun sheetIsFor(s: Sheet): Boolean {
        val o = s.ref?.objectValue ?: return false
        return if (reader.isPdf) o["page"]?.intValue == reader.page else o["spine"]?.intValue == reader.epubLocator?.spine
    }

    /** D36: a Mano drag on the calco moves the sheet relative to the page (page points, snapped to 0 within 8 pt). */
    fun moveCalco(dx: Double, dy: Double, commit: Boolean) {
        val c = current ?: return
        calcoOffset = (c.calcoDX + dx) to (c.calcoDY + dy)
        if (!commit) return
        reader.scope.launch {
            withContext(io) { runCatching { dev.lecturas.core.NotesSheets.setCalcoOffset(lib, c.pageId, c.calcoDX + dx, c.calcoDY + dy) } }
            calcoOffset = null
            reload()
        }
    }

    /** «Alinear con la página». */
    fun alignCalco() {
        val c = current ?: return
        reader.scope.launch {
            withContext(io) { runCatching { dev.lecturas.core.NotesSheets.setCalcoOffset(lib, c.pageId, 0.0, 0.0) } }
            reload()
        }
    }

    fun saveHeight() = prefs.edit().putFloat("notesHeight", heightFraction).apply()

    /** The offset while a drag is in progress (page points). */
    var calcoOffset by mutableStateOf<Pair<Double, Double>?>(null)
        private set

    fun flush() {
        val c = current ?: return
        runBlocking(io) { runCatching { NotesSheets.discardIfEmpty(lib, c.pageId) } }
    }

    private fun reference(): SheetReference? = runCatching {
        if (reader.isPdf) SheetReference.pdf(reader.page, reader.book.pageLabels)
        // CA7: an EPUB sheet carries its chapter; a book without a TOC chapter here gives no reference (as Apple's
        // `SheetReference.epub(_:bookId:locator:)`).
        // The book's own TOC, not the reader's spine-section stand-in for books without one.
        else (reader.epubLocator)?.let { l ->
            dev.lecturas.core.BookOutline.chapter(reader.epub?.outline().orEmpty(), l)?.title?.takeIf { it.isNotEmpty() }?.let { SheetReference.epub(l.spine, it, l.progression) }
        }
    }.getOrNull()

    /** The latest reload wins: an older one finishing later (it picked before a sheet was made) never undoes it. */
    private var reloadGen = 0
    /** A sheet a reload in flight is selecting: a later reload keeps it. */
    private var selecting: String? = null

    fun reload(select: String? = null) {
        val gen = ++reloadGen
        if (select != null) selecting = select
        val want = select ?: selecting
        reader.scope.launch {
            val r = withContext(io) {
                runCatching {
                    val all = lib.sheets(reader.bookId)
                    val pick = want?.takeIf { id -> all.any { it.pageId == id } } ?: current?.pageId?.takeIf { id -> all.any { it.pageId == id } }
                    val cur = pick?.let { id -> all.firstOrNull { it.pageId == id } }
                    val dl = cur?.let { runCatching { PageRenderer.displayList(lib.notesStore(), it.pageId) }.getOrNull() }
                    val st = all.associate { it.pageId to NotesSheets.sendState(lib, it.pageId) }
                    listOf(all, cur, dl, st, NotesSheets.sendCaption(lib, reader.bookId))
                }.onFailure { android.util.Log.w("LecturasNotes", "reload failed", it) }.getOrNull()
            } ?: return@launch
            if (gen != reloadGen) return@launch
            selecting = null
            @Suppress("UNCHECKED_CAST")
            sheets = r[0] as List<Sheet>
            current = r[1] as Sheet?
            display = r[2] as DisplayList?
            @Suppress("UNCHECKED_CAST")
            states = r[3] as Map<String, SheetSendState>
            caption = r[4] as String
            version++
        }
    }

    fun toggle() {
        expanded = false
        if (open) {
            flush()
            open = false
            followed = null
            syncCalco()
            reload()
            return
        }
        open = true
        syncCalco()
        followed = null
        followPage()
        reader.scope.launch {
            val id = withContext(io) {
                runCatching {
                    val ref = reference()
                    (NotesSheets.currentSheet(lib, reader.bookId, ref) ?: NotesSheets.createSheet(lib, reader.bookId, ref, if (calco) SheetPaper.LISO else SheetPaper.RAYADO, letter = !calco)).pageId
                }.onFailure { reader.message = LibraryModel.asLibreta(it).message }.getOrNull()
            }
            reload(id)
        }
    }

    fun showCalco(v: Boolean) {
        expanded = false
        calco = v
        prefs.edit().putBoolean("calco", v).apply()
        if (!v && tool == SheetTool.MANO) selectTool(previousTool.takeIf { it != SheetTool.MANO } ?: SheetTool.BOLIGRAFO)
        followed = null
        followPage()
        syncCalco()
    }

    fun copySticky(note: dev.lecturas.core.StickyNote, text: String, page: Int?) {
        val ref = page?.let { SheetReference.pdf(it, reader.book.pageLabels) } ?: reference()
        reader.scope.launch {
            val id = withContext(io) {
                runCatching {
                    val contents = mutableListOf<ElementContent>()
                    val h = if (text.isEmpty()) 0.0 else 16.0 + text.lines().sumOf { max(1, (it.length + 44) / 45) } * 24
                    require(h <= 650) { "El texto es demasiado largo para una hoja." }
                    if (text.isNotEmpty()) contents.add(ElementContent.Text(TextData(Rect(36.0, 30.0, 540.0, h),
                        text, TextMode.PLAIN, TextFont.HAND, 16.0, "#1C1C1E")))
                    val strokes = note.strokes.map { dev.libreta.core.StrokeBlob.decode(it.stroke).points }
                    val k = min(2.0, (720.0 - h) / max(170.0, strokes.maxOfOrNull { pts -> pts.maxOf { it.y } } ?: 0.0))
                    for (stroke in strokes) contents.add(ElementContent.stroke(dev.lecturas.core.Annotations.stickyInkStyle(),
                        stroke.map { it.copy(x = 36 + it.x * k, y = 42 + h + it.y * k) }))
                    val sheet = NotesSheets.createSheet(lib, reader.bookId, ref, SheetPaper.RAYADO, letter = true)
                    if (contents.isNotEmpty()) {
                        logOrCreate().addElements(contents, sheet.pageId)
                        NotesSheets.sheetDidChange(lib, sheet.pageId)
                    }
                    sheet.pageId
                }.onFailure { reader.message = LibraryModel.asLibreta(it).message }.getOrNull()
            } ?: return@launch
            showCalco(false)
            open = true
            expanded = true
            select(id)
            LecturasApp.changed()
        }
    }

    fun newSheet() {
        reader.scope.launch {
            val id = withContext(io) {
                runCatching {
                    current?.let { NotesSheets.discardIfEmpty(lib, it.pageId) }
                    // Sheets made from the calco are «Liso»; from the panel, «Rayado» (D35).
                    NotesSheets.createSheet(lib, reader.bookId, reference(), if (calco) SheetPaper.LISO else SheetPaper.RAYADO, letter = !calco).pageId
                }.onFailure { reader.message = LibraryModel.asLibreta(it).message }.getOrNull()
            }
            LecturasApp.changed()
            reload(id)
        }
    }

    fun select(id: String) {
        reader.scope.launch {
            withContext(io) { current?.takeIf { it.pageId != id }?.let { runCatching { NotesSheets.discardIfEmpty(lib, it.pageId) } } }
            reload(id)
        }
    }

    /** «p. 132 · ir»: the reader jumps to the sheet's reference. */
    fun goToReference(s: Sheet) {
        expanded = false
        val o = s.ref?.objectValue ?: return
        when (o["kind"]?.stringValue) {
            "pdf" -> o["page"]?.intValue?.let { reader.jumpTo(Locator.Pdf(it, null)) }
            "epub" -> o["spine"]?.intValue?.let { sp -> reader.jumpTo(Locator.Epub(sp, emptyList(), 0, 0.0)) }
        }
    }

    fun refLabel(s: Sheet): String? = s.refLabel.takeIf { it.isNotEmpty() }

    fun selectTool(t: SheetTool) {
        if (t == tool) return
        previousTool = tool
        tool = t
        if (t != SheetTool.MANO) prefs.edit().putInt("sheetTool", t.ordinal).apply()
    }

    fun switchToPrevious() = selectTool(previousTool)

    fun selectColor(c: String) {
        color = c
        prefs.edit().putString("sheetColor", c).apply()
        if (tool == SheetTool.GOMA || tool == SheetTool.TEXTO) selectTool(SheetTool.BOLIGRAFO)
    }

    val width: Double get() = InkGeometry.widthPresets(tool.ink ?: InkTool.BALLPOINT)[1]

    // MARK: Editing (LibretaCore operation log)

    private fun logOrCreate(): OperationLog = log ?: NotesSheets.operationLog(lib, reader.bookId, session).also { log = it }

    private fun edit(body: (OperationLog, String) -> Unit) {
        val c = current ?: return
        reader.scope.launch {
            withContext(io) {
                runCatching {
                    body(logOrCreate(), c.pageId)
                    NotesSheets.sheetDidChange(lib, c.pageId)
                }.onFailure { reader.message = LibraryModel.asLibreta(it).message }
            }
            LecturasApp.changed()
            reload()
        }
    }

    fun addStroke(points: List<StrokePoint>, ink: InkTool) {
        val style = StrokeStyle.of(ink, color, width)
        edit { log, page -> log.addElements(listOf(ElementContent.stroke(style, points)), page) }
    }

    fun erase(path: List<Point>, radius: Double) = edit { log, page ->
        val r = Eraser.erase(path, radius, EraserMode.STROKE, lib.notesStore().elements(page))
        if (r.removedIds.isNotEmpty()) log.removeElements(r.removedIds)
    }

    fun addText(x: Double, y: Double, text: String) {
        val t = text.trim()
        if (t.isEmpty()) return
        val pageW = current?.let { lib.notesStore().page(it.pageId)?.paper?.width } ?: 420.0
        val w = min(320.0, max(80.0, pageW - x - 24))
        edit { log, page ->
            log.addElements(listOf(ElementContent.Text(TextData(Rect(x, y, w, 40.0), t, TextMode.PLAIN, TextFont.HAND, 18.0, color)), ), page)
        }
    }

    fun undo() = history { it.undo() }
    fun redo() = history { it.redo() }

    private fun history(body: (OperationLog) -> Unit) {
        val c = current ?: return
        reader.scope.launch {
            withContext(io) {
                runCatching { body(logOrCreate()); NotesSheets.sheetDidChange(lib, c.pageId) }.onFailure { reader.message = LibraryModel.asLibreta(it).message }
            }
            reload()
        }
    }

    fun setPaper(p: SheetPaper) {
        val c = current ?: return
        reader.scope.launch {
            withContext(io) { runCatching { NotesSheets.setPaper(lib, c.pageId, p) } }
            reload()
        }
    }

    fun delete(s: Sheet) {
        reader.scope.launch {
            withContext(io) { runCatching { NotesSheets.deleteSheet(lib, s.pageId) } }
            if (current?.pageId == s.pageId) current = null
            reader.undoBanner = null
            LecturasApp.changed()
            reload(sheets.firstOrNull { it.pageId != s.pageId }?.pageId)
        }
    }
}

// MARK: Panel

@Composable
private fun SendNotesMenu(notes: NotesModel, send: (Book, LibretaPackages.Scope) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { expanded = true }, modifier = Modifier.testTag("send-notes")) {
            Icon(Icons.AutoMirrored.Filled.Send, "Enviar a Libreta")
        }
        DropdownMenu(expanded, { expanded = false }) {
            Text(notes.caption, fontSize = 12.sp, modifier = Modifier.padding(16.dp).testTag("send-caption"))
            DropdownMenuItem(text = { Text("Enviar notas a Libreta") }, onClick = {
                expanded = false
                send(notes.reader.book, LibretaPackages.Scope.Changed)
            })
            DropdownMenuItem(text = { Text("Solo esta hoja") }, enabled = notes.current != null, onClick = {
                expanded = false
                notes.current?.let { send(notes.reader.book, LibretaPackages.Scope.Sheets(listOf(it.pageId))) }
            })
        }
    }
}

@Composable
fun NotesPanel(notes: NotesModel, send: (Book, LibretaPackages.Scope) -> Unit, modifier: Modifier, compact: Boolean, dense: Boolean = false) {
    if (dense) { DenseNotesPanel(notes, send, modifier); return }
    val p = LocalPalette.current
    var menu by remember { mutableStateOf(false) }
    val screenH = androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp.toFloat()
    Surface(color = p.bar, modifier = modifier.testTag("notes-panel"), shadowElevation = 6.dp) {
        Column {
            Box(
                Modifier.fillMaxWidth().height(24.dp).testTag("notes-handle")
                    .clickable(onClickLabel = if (notes.expanded) "Volver al panel" else "Pantalla completa") {
                        notes.expanded = !notes.expanded
                    }
                    .pointerInput(notes, compact, screenH) {
                        var distance = 0f
                        var start = 0.5f
                        detectDragGestures(
                            onDragStart = { distance = 0f; start = notes.heightFraction },
                            onDragCancel = { notes.heightFraction = start },
                            onDragEnd = {
                                if (distance < -48 && notes.expanded) notes.expanded = false
                                else if (distance > (if (compact) screenH * 0.22f else 64f)) {
                                    notes.heightFraction = start
                                    notes.expanded = true
                                } else if (compact) notes.saveHeight()
                            }
                        ) { change, delta ->
                            change.consume()
                            distance -= (if (compact) delta.y else delta.x) / density
                            if (!notes.expanded && compact) notes.heightFraction = (start + distance / screenH).coerceIn(0.35f, 0.7f)
                        }
                    },
                contentAlignment = Alignment.Center,
            ) { Box(Modifier.width(48.dp).height(5.dp).background(p.border, RoundedCornerShape(3.dp))) }
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                SendNotesMenu(notes, send)
                Spacer(Modifier.weight(1f))
                LChip("Panel", !notes.calco, { notes.showCalco(false) })
                Spacer(Modifier.width(6.dp))
                LChip("Calco", notes.calco, { notes.showCalco(true) })
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert, "Opciones de la hoja") }
                    DropdownMenu(menu, { menu = false }) {
                        for (paper in SheetPaper.entries) DropdownMenuItem(text = { Text(paper.displayName) }, onClick = { menu = false; notes.setPaper(paper) })
                        HorizontalDivider()
                        notes.current?.let { c ->
                            DropdownMenuItem(text = { Text("Borrar hoja", color = ComposeColor(0xFFB3261E)) }, onClick = { menu = false; notes.delete(c) })
                        }
                    }
                }
                IconButton(onClick = { notes.toggle() }) { Icon(Icons.Default.Close, "Cerrar notas") }
            }
            SheetToolRow(notes, withHand = false)
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                notes.current?.let { c ->
                    notes.refLabel(c)?.let { label ->
                        Surface(
                            onClick = { notes.goToReference(c) }, shape = RoundedCornerShape(14.dp), color = p.accentSoft,
                            modifier = Modifier.testTag("sheet-ref-chip").semantics { contentDescription = "Ir a $label" },
                        ) { Text("$label · ir", color = p.accentText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)) }
                    }
                }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = { notes.newSheet() }, modifier = Modifier.testTag("new-sheet")) {
                    Text("+ Hoja en " + if (notes.reader.isPdf) dev.lecturas.core.ReaderFormat.pageLabel(notes.reader.page, notes.reader.book.pageLabels) else "este capítulo")
                }
            }
            // The sheet's own area: clipped, never under the footer.
            Box(Modifier.weight(1f).fillMaxWidth().clipToBounds().background(if (p.dark) ComposeColor(0xFF1E1E1C) else ComposeColor(0xFFE4E0D8))) {
                if (notes.current != null) SheetCanvas(notes, calco = false, Modifier.fillMaxSize())
            }
            val others = notes.sheets.filter { it.pageId != notes.current?.pageId }.sortedBy { kotlin.math.abs(it.position - (notes.current?.position ?: 0.0)) }.take(3)
            if (others.isNotEmpty()) Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Otras hojas de este libro", fontSize = 12.sp, color = p.secondary)
                for (s in others) LChip(s.refLabel.ifEmpty { "Hoja" }, false, { notes.select(s.pageId) })
            }

        }
    }
}

/**
 * The panel on a short screen (a phone in landscape, < 480 dp tall; review round 2): the reader's bars are hidden
 * meanwhile, the header and the tools share one row, and the reference, «+ Hoja» and «Enviar» share the footer, so the
 * sheet keeps most of the height.
 */
@Composable
private fun DenseNotesPanel(notes: NotesModel, send: (Book, LibretaPackages.Scope) -> Unit, modifier: Modifier) {
    val p = LocalPalette.current
    var menu by remember { mutableStateOf(false) }
    Surface(color = p.bar, modifier = modifier.testTag("notes-panel"), shadowElevation = 6.dp) {
        Column(Modifier.statusBarsPadding().navigationBarsPadding()) {
            SheetToolRow(notes, withHand = false, leading = {
                Text("Notas", fontFamily = Fonts.InterSemiBold, fontSize = 14.sp, color = p.text, modifier = Modifier.padding(start = 4.dp, end = 4.dp))
            }, pinned = {
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert, "Opciones de la hoja") }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem(text = { Text("Calco") }, onClick = { menu = false; notes.showCalco(true) })
                        HorizontalDivider()
                        for (paper in SheetPaper.entries) DropdownMenuItem(text = { Text(paper.displayName) }, onClick = { menu = false; notes.setPaper(paper) })
                        notes.current?.let { c ->
                            DropdownMenuItem(text = { Text("Solo esta hoja a Libreta") }, onClick = { menu = false; send(notes.reader.book, LibretaPackages.Scope.Sheets(listOf(c.pageId))) })
                            HorizontalDivider()
                            DropdownMenuItem(text = { Text("Borrar hoja", color = ComposeColor(0xFFB3261E)) }, onClick = { menu = false; notes.delete(c) })
                        }
                    }
                }
                IconButton(onClick = { notes.toggle() }) { Icon(Icons.Default.Close, "Cerrar notas") }
            })
            Box(Modifier.weight(1f).fillMaxWidth().clipToBounds().background(if (p.dark) ComposeColor(0xFF1E1E1C) else ComposeColor(0xFFE4E0D8))) {
                if (notes.current != null) SheetCanvas(notes, calco = false, Modifier.fillMaxSize())
            }
            HorizontalDivider(color = p.border)
            Row(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                notes.current?.let { c ->
                    notes.refLabel(c)?.let { label ->
                        Surface(
                            onClick = { notes.goToReference(c) }, shape = RoundedCornerShape(14.dp), color = p.accentSoft,
                            modifier = Modifier.testTag("sheet-ref-chip").semantics { contentDescription = "Ir a $label" },
                        ) { Text("$label · ir", color = p.accentText, fontSize = 13.sp, maxLines = 1, modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)) }
                    }
                }
                TextButton(onClick = { notes.newSheet() }, modifier = Modifier.testTag("new-sheet")) { Text("+ Hoja", maxLines = 1) }
                Spacer(Modifier.weight(1f))
                SendNotesMenu(notes, send)
            }
        }
    }
}

/** The calco row (D35): Mano first, then the sheet tools, colors, «Nueva hoja en p. N» and undo. */
@Composable
fun CalcoToolRow(notes: NotesModel) {
    val p = LocalPalette.current
    Surface(color = p.bar) {
        Column {
            SheetToolRow(notes, withHand = true, pinned = {
                // Pinned at the end (never scrolled off, review round 2); short on narrow screens, the full label for TalkBack.
                val full = "Nueva hoja en " + if (notes.reader.isPdf) dev.lecturas.core.ReaderFormat.pageLabel(notes.reader.page, notes.reader.book.pageLabels) else "este capítulo"
                val narrow = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp < 900
                TextButton(onClick = { notes.newSheet() }, modifier = Modifier.testTag("calco-new-sheet").semantics { contentDescription = full }) {
                    Text(if (narrow) "+ Hoja" else full, maxLines = 1)
                }
            })
            HorizontalDivider(color = p.border)
        }
    }
}

/**
 * The sheet tools and colors (scrolling sideways when they do not fit), then — pinned, never scrolled off — undo, redo
 * and `pinned` (review round 2: on phones and 800 dp tablets the end of the row was cut).
 */
@Composable
private fun SheetToolRow(notes: NotesModel, withHand: Boolean, leading: @Composable () -> Unit = {}, pinned: @Composable () -> Unit = {}) {
    val p = LocalPalette.current
    Row(Modifier.fillMaxWidth().testTag(if (withHand) "calco-tools" else "sheet-tools"), verticalAlignment = Alignment.CenterVertically) {
    Row(
        Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(start = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        leading()
        val tools = if (withHand) listOf(SheetTool.MANO) + SheetTool.entries.filter { it != SheetTool.MANO } else SheetTool.entries.filter { it != SheetTool.MANO }
        for (t in tools) {
            val on = notes.tool == t
            Box(
                Modifier.height(36.dp).clip(RoundedCornerShape(8.dp)).background(if (on) p.accentSoft else ComposeColor.Transparent)
                    .clickable { notes.selectTool(t) }.padding(horizontal = 10.dp).semantics { selected = on }.testTag("sheet-tool-" + t.name.lowercase()),
                contentAlignment = Alignment.Center,
            ) { Text(t.label, fontSize = 13.sp, color = if (on) p.accentText else p.text, fontFamily = Fonts.InterMedium) }
        }
        Box(Modifier.padding(horizontal = 4.dp).width(1.dp).height(22.dp).background(p.border))
        for (c in sheetColors) {
            val on = c == notes.color && notes.tool.ink != null
            Box(
                Modifier.size(34.dp).clickable { notes.selectColor(c) }.semantics { contentDescription = "Color $c"; selected = on },
                contentAlignment = Alignment.Center,
            ) { Box(Modifier.size(20.dp).background(hexColor(c), CircleShape).border(if (on) 2.dp else 0.dp, if (on) p.accent else ComposeColor.Transparent, CircleShape)) }
        }
    }
        IconButton(onClick = { notes.undo() }) { Icon(Icons.AutoMirrored.Filled.Undo, "Deshacer en la hoja") }
        IconButton(onClick = { notes.redo() }) { Icon(Icons.AutoMirrored.Filled.Redo, "Rehacer en la hoja") }
        pinned()
    }
}

/** The «Notas · n» tab: every sheet in page order with its label, date and send state. */
@Composable
fun SheetList(notes: NotesModel, send: (Book, LibretaPackages.Scope) -> Unit, afterJump: () -> Unit = {}) {
    val p = LocalPalette.current
    var confirm by remember { mutableStateOf<Sheet?>(null) }
    if (notes.sheets.isEmpty()) Text("Este libro todavía no tiene hojas de notas. Tocá «Notas» para empezar una.", color = p.secondary, modifier = Modifier.padding(16.dp))
    LazyColumn(Modifier.fillMaxSize().testTag("sheet-list")) {
        items(notes.sheets, key = { it.pageId }) { s ->
            Row(Modifier.fillMaxWidth().clickable { if (!notes.open) notes.toggle(); notes.select(s.pageId); notes.goToReference(s); afterJump() }.padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(s.refLabel.ifEmpty { "Sin referencia" }, fontSize = 14.sp, color = p.text, fontFamily = Fonts.InterMedium)
                    Text(Format.date(s.createdAt, ZoneId.systemDefault()), fontSize = 12.sp, color = p.secondary)
                    when (notes.states[s.pageId]) {
                        SheetSendState.SENT -> Text("Enviada", fontSize = 11.sp, color = ComposeColor(0xFF2E7D4F))
                        SheetSendState.CHANGED -> Text("Cambiada desde el envío", fontSize = 11.sp, color = ComposeColor(0xFFB26B00))
                        else -> {}
                    }
                }
                TextButton(onClick = { send(notes.reader.book, LibretaPackages.Scope.Sheets(listOf(s.pageId))) }) { Text("Enviar") }
                IconButton(onClick = { confirm = s }) { Icon(Icons.Default.Close, "Borrar hoja") }
            }
        }
    }
    confirm?.let { s ->
        AlertDialog(
            onDismissRequest = { confirm = null }, title = { Text("¿Borrar la hoja?") },
            text = { Text("Se borra «${s.refLabel.ifEmpty { "Hoja" }}» de este libro. Lo enviado a Libreta no cambia.") },
            confirmButton = { TextButton(onClick = { notes.delete(s); confirm = null }) { Text("Borrar", color = ComposeColor(0xFFB3261E)) } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("Cancelar") } },
        )
    }
}

/**
 * The calco: the sheet over the page area — only the paper's tint at the chosen opacity (never template lines, D35),
 * a dashed accent border — and its chip «Calco · p. 847» (opacity, «Panel», «Alinear con la página», «Ocultar calco»)
 * at the bottom edge, off the top of the sheet.
 */
@Composable
fun CalcoOverlay(notes: NotesModel, modifier: Modifier) {
    val p = LocalPalette.current
    var menu by remember { mutableStateOf(false) }
    LaunchedEffect(notes.reader.page, notes.reader.epubLocator?.spine) { notes.followPage() }
    Box(modifier) {
        if (notes.current != null) SheetCanvas(notes, calco = true, Modifier.fillMaxSize())
        Surface(shape = RoundedCornerShape(16.dp), color = p.bar, shadowElevation = 4.dp,
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 8.dp).testTag("calco-chip")) {
            Row(Modifier.padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Calco" + (notes.current?.let { notes.refLabel(it) }?.let { " · $it" } ?: ""), fontSize = 13.sp, color = p.text, maxLines = 1)
                Slider(notes.opacity, { notes.opacity = it }, valueRange = 0.1f..0.9f, modifier = Modifier.width(120.dp).semantics { contentDescription = "Opacidad" })
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert, "Opciones del calco") }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem(text = { Text("Panel") }, onClick = { menu = false; notes.showCalco(false) })
                        DropdownMenuItem(text = { Text("Alinear con la página") }, onClick = { menu = false; notes.alignCalco() })
                        DropdownMenuItem(text = { Text("Ocultar calco") }, onClick = { menu = false; notes.toggle() })
                    }
                }
            }
        }
    }
}

@Composable
private fun SheetCanvas(notes: NotesModel, calco: Boolean, modifier: Modifier) {
    val context = LocalContext.current
    var textAt by remember { mutableStateOf<Pair<Double, Double>?>(null) }
    AndroidView(
        factory = { SheetCanvasView(context, notes, calco).apply { onText = { x, y -> textAt = x to y }; tag = "sheet-canvas" } },
        update = { v -> notes.version; notes.opacity; notes.tool; notes.color; notes.calcoOffset; v.calco = calco; v.invalidate(); v.synced() },
        modifier = modifier,
    )
    textAt?.let { (x, y) ->
        var t by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { textAt = null }, title = { Text("Texto") },
            text = { OutlinedTextField(t, { t = it }, modifier = Modifier.fillMaxWidth().height(120.dp)) },
            confirmButton = { TextButton(onClick = { notes.addText(x, y, t); textAt = null }) { Text("Agregar") } },
            dismissButton = { TextButton(onClick = { textAt = null }) { Text("Cancelar") } },
        )
    }
}

/**
 * A notes sheet: the paper and the elements from LibretaCore's display list, fit to the width (Panel) or to the page
 * area (Calco, registered with the page under it at any zoom). The pen writes with the sheet tool; the finger scrolls
 * (Panel), or in Calco drives the page under it — turn, pinch, pan — and the sheet follows (D35, D36). Ink goes through
 * [InkCapture] (front-buffered, predicted).
 */
@SuppressLint("ViewConstructor")
class SheetCanvasView(context: Context, private val notes: NotesModel, var calco: Boolean) : FrameLayout(context) {
    private val density: Float get() = resources.displayMetrics.density
    private val ink = InkCapture(this)
    var onText: (Double, Double) -> Unit = { _, _ -> }
    private var scroll = 0f
    private var zoom = 1f
    private var stroke: InkCapture.Stroke? = null
    private var erasePath: ArrayList<Point>? = null
    private var pending: android.graphics.Path? = null
    private var pendingColor = 0
    /** The system Back gesture stays off strokes starting at the screen's edge (review round 3). */
    internal val edges = EdgeGuard(this)
    private var penInRange = false

    init {
        setWillNotDraw(false)
        contentDescription = "Hoja de notas"
    }

    /** A sheet tool writes or erases (everything but Mano), or the pen is in range: the edges are the sheet's. */
    private fun guardEdges(at: Float? = null) = edges.update(notes.tool != SheetTool.MANO || penInRange, at)

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        guardEdges()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        ink.attached()
        notes.reader.onPageMoved = followPage
    }

    override fun onDetachedFromWindow() {
        ink.detached()
        if (notes.reader.onPageMoved === followPage) notes.reader.onPageMoved = null
        super.onDetachedFromWindow()
    }

    private var seen = -1

    fun synced() {
        guardEdges()
        if (seen != notes.version) {
            seen = notes.version
            pending = null
            ink.cancelAfterCommit()
        }
    }

    private fun pageSize(): Pair<Float, Float> = notes.display?.size?.let { it.width.toFloat() to it.height.toFloat() } ?: (420f to 595f)

    /** Calco over a PDF page: where the page is now (zoomed, panned, sliding), so the sheet registers with it (D36). */
    private fun pageRect(): android.graphics.RectF? {
        if (!calco || !notes.reader.isPdf) return null
        val r = notes.reader.pageViewRect?.invoke() ?: return null
        val loc = IntArray(2).also { getLocationOnScreen(it) }
        return r.apply { offset(-loc[0].toFloat(), -loc[1].toFloat()) }
    }

    private val followPage: () -> Unit = { if (calco) invalidate() }

    private fun scale(): Float {
        val (w, h) = pageSize()
        val m = 12 * density
        pageRect()?.let { return min(it.width() / w, it.height() / h) }
        val fit = min((width - 2 * m) / w, (height - 2 * m) / h).coerceAtLeast(0.01f)
        return if (calco) fit else fit * zoom
    }

    private fun matrix(): Matrix {
        val (w, h) = pageSize()
        val s = scale()
        val r = pageRect()
        val left = r?.left ?: ((width - w * s) / 2)
        val top = r?.top ?: if (calco) (height - h * s) / 2 else 12 * density - scroll
        // D36: the calco sheet sits at its stored offset (or the one being dragged), in page points.
        val (dx, dy) = if (calco) notes.calcoOffset ?: notes.current?.let { it.calcoDX to it.calcoDY } ?: (0.0 to 0.0) else (0.0 to 0.0)
        return Matrix().apply { setScale(s, s); postTranslate(left + dx.toFloat() * s, top + dy.toFloat() * s) }
    }

    private fun toPage(x: Float, y: Float): Pair<Double, Double> {
        val inv = Matrix().also { matrix().invert(it) }
        val pts = floatArrayOf(x, y)
        inv.mapPoints(pts)
        return pts[0].toDouble() to pts[1].toDouble()
    }

    private val paperPaint = Paint()
    private val border = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; color = 0xFF2B59C3.toInt(); pathEffect = DashPathEffect(floatArrayOf(10f, 6f), 0f)
    }

    override fun onDraw(canvas: Canvas) {
        val dl = notes.display ?: return
        val (w, h) = pageSize()
        canvas.save()
        // Nothing of the sheet is drawn outside its area (the footer and chips stay clear).
        canvas.clipRect(0, 0, width, height)
        canvas.concat(matrix())
        paperPaint.color = dl.background.argb
        if (calco) paperPaint.alpha = (notes.opacity * 255).toInt()
        canvas.drawRect(0f, 0f, w, h, paperPaint)
        // The panel draws the paper's lines as Libreta does; the calco only the tint (D35). Ink is always opaque.
        val list = if (calco) dl.copy(layers = dl.layers - dev.libreta.core.DisplayLayer.PAPER) else dl
        DisplayListPainter.draw(canvas, list, PaintContext(null, scale()), fillBackground = false)
        pending?.let { canvas.drawPath(it, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = pendingColor }) }
        if (!ink.frontBuffered) stroke?.let { WetInk.draw(canvas, it.wet.frame(null, scale())) }
        if (calco) { border.strokeWidth = 1.5f / scale(); canvas.drawRect(0f, 0f, w, h, border) }
        canvas.restore()
    }

    private val scaleDetector = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean {
            if (!calco) { zoom = (zoom * d.scaleFactor).coerceIn(0.5f, 4f); invalidate() }
            return true
        }
    })

    private var fingerDownX = 0f
    private var fingerDownY = 0f

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, dx: Float, dy: Float): Boolean {
            if (calco) return false
            val (_, h) = pageSize()
            scroll = (scroll + dy).coerceIn(0f, max(0f, h * scale() + 24 * density - height))
            invalidate()
            return true
        }

        override fun onFling(e1: MotionEvent?, e2: MotionEvent, vx: Float, vy: Float): Boolean {
            // Calco: the finger turns the book's pages under the sheet (D35).
            if (!calco || kotlin.math.abs(vx) < 300 * density || kotlin.math.abs(vx) < kotlin.math.abs(vy)) return false
            notes.reader.turnPage(if (vx < 0) 1 else -1)
            return true
        }

        override fun onSingleTapUp(e: MotionEvent): Boolean {
            if (!calco) return false
            when {
                e.x < width * 0.18f -> notes.reader.turnPage(-1)
                e.x > width * 0.82f -> notes.reader.turnPage(1)
                else -> notes.reader.chrome = !notes.reader.chrome
            }
            return true
        }
    })

    private val button = PenButton { notes.switchToPrevious() }
    private val palm = PalmPolicy(resources.displayMetrics.xdpi / 25.4f)
    private var ignoreFingers = false
    private var dragFrom: Pair<Double, Double>? = null

    /** The S Pen side button: a press and release without touching switches to the previous sheet tool (D28). */
    override fun onGenericMotionEvent(e: MotionEvent): Boolean {
        // A mouse is not a pen in range: its hover never makes fingers be ignored (review round 3).
        if (!PalmPolicy.hoverIsPen(e.getToolType(0))) return super.onGenericMotionEvent(e)
        button.generic(e.actionMasked, e.actionButton, e.buttonState)
        when (e.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> { palm.penHovering = true; penInRange = true; guardEdges(e.y) }
            MotionEvent.ACTION_HOVER_EXIT -> { palm.penHovering = false; penInRange = false; guardEdges() }
        }
        return true
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        parent?.requestDisallowInterceptTouchEvent(true)
        val pen = PalmPolicy.isPen(e.getToolType(0))
        if (!pen && stroke == null && erasePath == null && dragFrom == null) {
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                val (t, major, canceled) = PalmPolicy.of(e, 0)
                ignoreFingers = palm.ignoreFinger(e.eventTime, t, major, canceled)
                fingerDownX = e.x; fingerDownY = e.y
            }
            if (ignoreFingers) return true
            if (e.actionMasked == MotionEvent.ACTION_POINTER_DOWN && PalmPolicy.isPen(e.getToolType(e.actionIndex))) { ignoreFingers = true; return true }
            // Calco over a PDF: the fingers drive the page under it (turn, pinch, pan) and the sheet follows (D35).
            val forward = notes.reader.calcoFinger
            if (calco && notes.reader.isPdf && forward != null) {
                val loc = IntArray(2).also { getLocationOnScreen(it) }
                val screen = MotionEvent.obtain(e).apply { offsetLocation(loc[0].toFloat(), loc[1].toFloat()) }
                try { forward(screen) } finally { screen.recycle() }
                return true
            }
            scaleDetector.onTouchEvent(e)
            gestures.onTouchEvent(e)
            return true
        }
        if (pen) {
            button.touch(e.actionMasked, e.buttonState)
            if (e.actionMasked == MotionEvent.ACTION_DOWN || e.actionMasked == MotionEvent.ACTION_MOVE) guardEdges(e.y)
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                palm.penDown()
                // Every pen sample as it arrives, not batched to the next frame (as Libreta's sheets, review round 2).
                requestUnbufferedDispatch(e)
            }
            if (e.actionMasked == MotionEvent.ACTION_UP || e.actionMasked == MotionEvent.ACTION_CANCEL) palm.penUp(e.eventTime)
        }
        val (x, y) = toPage(e.x, e.y)
        // D36: under Mano the pen drags the calco sheet; it never writes.
        if (calco && notes.tool == SheetTool.MANO) {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> dragFrom = x to y
                MotionEvent.ACTION_MOVE -> dragFrom?.let { (fx, fy) -> notes.moveCalco(x - fx, y - fy, commit = false); invalidate() }
                MotionEvent.ACTION_UP -> {
                    val f = dragFrom
                    dragFrom = null
                    if (f != null) {
                        val dx = x - f.first
                        val dy = y - f.second
                        if (kotlin.math.hypot(dx, dy) * scale() > 8 * density) notes.moveCalco(dx, dy, commit = true) else notes.moveCalco(0.0, 0.0, commit = false)
                    }
                }
                MotionEvent.ACTION_CANCEL -> { dragFrom = null; notes.moveCalco(0.0, 0.0, commit = false) }
            }
            return true
        }
        if (!calco && notes.tool == SheetTool.MANO) return true
        val erasing = e.getToolType(0) == MotionEvent.TOOL_TYPE_ERASER || notes.tool == SheetTool.GOMA ||
            (e.buttonState and PenButton.STYLUS_BUTTONS) != 0
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (erasing) { erasePath = arrayListOf(Point(x, y)); return true }
                if (notes.tool == SheetTool.TEXTO) return true
                val t = notes.tool.ink ?: return true
                ink.record(e)
                stroke = ink.Stroke(t, notes.color, notes.width, e.getPointerId(0), e.eventTime, e.getToolType(0) == MotionEvent.TOOL_TYPE_STYLUS,
                    { vx, vy -> toPage(vx, vy) }, matrix(), scale()).also { it.add(e) }
            }
            MotionEvent.ACTION_MOVE -> {
                erasePath?.add(Point(x, y))
                stroke?.let { ink.record(e); it.add(e) }
            }
            MotionEvent.ACTION_UP -> {
                erasePath?.let { notes.erase(it, 6.0); erasePath = null; return true }
                val s = stroke
                stroke = null
                if (s == null) {
                    if (notes.tool == SheetTool.TEXTO) onText(x, y)
                    return true
                }
                val pts = s.finish(e)
                if (pts.isEmpty()) { ink.cancel(); return true }
                val style = StrokeStyle.of(s.tool, notes.color, notes.width)
                val o = InkGeometry.outline(pts, style, 0)
                val c = o.paint.color
                pendingColor = ((c.a * o.paint.opacity).toInt().coerceIn(0, 255) shl 24) or (c.r shl 16) or (c.g shl 8) or c.b
                pending = android.graphics.Path().also { pth -> for (vp in o.paths) pth.addPath(DisplayListPainter.path(vp)) }
                invalidate()
                notes.addStroke(pts, s.tool)
            }
            MotionEvent.ACTION_CANCEL -> { stroke = null; erasePath = null; ink.cancel() }
        }
        return true
    }
}
