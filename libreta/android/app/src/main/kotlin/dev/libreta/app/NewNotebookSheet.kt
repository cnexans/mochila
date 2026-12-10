package dev.libreta.app

import android.graphics.Bitmap
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverRenderer
import dev.libreta.core.CoverSpec
import dev.libreta.core.Notebook
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperOrientation
import dev.libreta.core.PaperPalette
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import kotlinx.coroutines.withContext

/** Accessibility names of the covers (as in the NewNotebook mockup). */
fun coverName(design: CoverDesign): String = when (design) {
    CoverDesign.CLASSIC_GREEN -> "Clásica verde"
    CoverDesign.CLASSIC_BLUE -> "Clásica azul"
    CoverDesign.CLASSIC_RED -> "Clásica roja"
    CoverDesign.CLASSIC_MUSTARD -> "Clásica mostaza"
    CoverDesign.CLASSIC_GRAY -> "Clásica gris"
    CoverDesign.CLASSIC_PINK -> "Clásica rosa"
    CoverDesign.STRIPES -> "Rayas diagonales"
    else -> design.displayName
}

fun templateName(t: PaperTemplate): String = when (t) {
    PaperTemplate.BLANK -> "Lisa"
    PaperTemplate.RULED_NARROW -> "Rayada angosta"
    PaperTemplate.RULED_MEDIUM -> "Rayada media"
    PaperTemplate.RULED_WIDE -> "Rayada ancha"
    PaperTemplate.GRID_5 -> "Cuadriculada 5 mm"
    PaperTemplate.GRID_10 -> "Cuadriculada 1 cm"
    PaperTemplate.DOTS -> "Punteada"
    PaperTemplate.CORNELL -> "Cornell"
    PaperTemplate.STAFF -> "Pentagrama"
    PaperTemplate.ISOMETRIC -> "Isométrica"
}

/** Paper drawn from the core's geometry (template pickers, previews). */
@Composable
fun PaperPreview(render: RenderService, paper: PaperSpec, widthPx: Int, modifier: Modifier = Modifier) {
    val bitmap by produceState<Bitmap?>(null, paper, widthPx) {
        value = withContext(render.dispatcher) { runCatching { render.renderPage(PaperGeometry.displayList(paper), paper, widthPx) }.getOrNull() }
    }
    Box(modifier.background(Color(PaperPalette.colors(paper.color).paper.argb))) {
        bitmap?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxWidth(), contentScale = ContentScale.FillWidth) }
    }
}

/** A template choice: the margin line stays only on ruled paper (it is stored off for the others). */
fun PaperSpec.choosingTemplate(t: PaperTemplate): PaperSpec = with(template = t, margin = margin && PaperGeometry.ruleSpacing(t) != null)

/** «Línea de margen» (docs/SPEC.md "Paper": the optional margin line 25 mm from the left), for ruled paper only. */
@Composable
fun MarginToggle(paper: PaperSpec, modifier: Modifier = Modifier, onChange: (PaperSpec) -> Unit) {
    if (PaperGeometry.ruleSpacing(paper.template) == null) return
    Row(verticalAlignment = Alignment.CenterVertically, modifier = modifier.clickable { onChange(paper.with(margin = !paper.margin)) }) {
        Checkbox(paper.margin, { onChange(paper.with(margin = it)) })
        Text("Línea de margen")
    }
}

/**
 * «Nueva libreta» (NewNotebook mockup): live preview (cover + first page), title, 16 covers + color + own photo,
 * template (10), paper color (4), size and orientation. Defaults: classic green, ruled-medium, organic, A4 portrait.
 * With `editing`, only the cover part (library «Cambiar portada»).
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun NewNotebookSheet(
    vm: AppViewModel, host: AppHost, editing: Notebook? = null,
    onDismiss: () -> Unit, onCreate: (String, CoverSpec, PaperSpec) -> Unit,
) {
    var title by remember { mutableStateOf(editing?.title ?: "") }
    var cover by remember { mutableStateOf(editing?.cover ?: CoverSpec.default) }
    var paper by remember { mutableStateOf(editing?.defaultPaper ?: PaperSpec.default) }
    val px = with(LocalDensity.current) { 1.dp.roundToPx() }

    val choices: @Composable () -> Unit = {
                Section("Portada · 16 diseños")
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    for (d in CoverDesign.vectorDesigns) {
                        val selected = cover.design == d
                        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.width(64.dp)) {
                            CoverImage(
                                vm.render, CoverSpec.of(d, if (d.isClassic) null else CoverRenderer.defaultColor(d), showTitle = false), "", PaperSpec.default,
                                56 * px, null,
                                Modifier.width(52.dp)
                                    .border(BorderStroke(if (selected) 3.dp else 0.dp, if (selected) MaterialTheme.colorScheme.primary else Color.Transparent), RoundedCornerShape(6.dp))
                                    .clickable {
                                        cover = CoverSpec.of(d, if (d.isClassic) null else CoverRenderer.defaultColor(d), cover.showTitle)
                                    }
                                    .semantics { contentDescription = coverName(d); role = Role.RadioButton; this.selected = selected }
                                    .testTag("cover:" + d.raw),
                            )
                            // Whole words (two lines at most): «Geométrico», «Degradado» fit at any width.
                            Text(
                                if (d.isClassic) coverName(d).removePrefix("Clásica ").replaceFirstChar { it.uppercase() } else d.displayName,
                                style = MaterialTheme.typography.labelSmall, maxLines = 2, textAlign = TextAlign.Center,
                                overflow = TextOverflow.Ellipsis, modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }

                Section("Color")
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    val chips: List<Pair<String, () -> Unit>> = if (cover.design.isClassic || cover.design == CoverDesign.PHOTO) {
                        CoverDesign.vectorDesigns.filter { it.isClassic }.map { d -> d.classicColor!! to { cover = CoverSpec.of(d, null, cover.showTitle) } }
                    } else {
                        CoverRenderer.variants(cover.design).map { v -> v.color to { cover = cover.copy(color = v.color) } }
                    }
                    val names = if (cover.design.isClassic || cover.design == CoverDesign.PHOTO) {
                        CoverDesign.vectorDesigns.filter { it.isClassic }.map { coverName(it).removePrefix("Clásica ").replaceFirstChar { c -> c.uppercase() } }
                    } else CoverRenderer.variants(cover.design).map { it.name }
                    chips.forEachIndexed { i, (hex, pick) ->
                        val selected = cover.color.equals(hex, ignoreCase = true) && cover.design != CoverDesign.PHOTO
                        Box(
                            Modifier.size(36.dp).clip(CircleShape)
                                .background(Color(android.graphics.Color.parseColor(hex)))
                                .border(BorderStroke(if (selected) 3.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else Color(0x33000000)), CircleShape)
                                .clickable(onClick = pick)
                                .semantics { contentDescription = names.getOrElse(i) { hex }; role = Role.RadioButton; this.selected = selected },
                        )
                    }
                    TextButton({
                        host.pickImage { uri -> vm.importCoverImage(uri) { asset -> cover = CoverSpec(CoverDesign.PHOTO, "#3A3A3C", cover.showTitle, asset) } }
                    }) { Text("Foto propia…") }
                }

                if (editing == null) {
                    Section("Plantilla · 10")
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        for (t in PaperTemplate.values()) {
                            val selected = paper.template == t
                            Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.width(64.dp)) {
                                PaperPreview(
                                    vm.render, PaperSpec.standard(t, templatePreviewColor(paper.color), PaperSize.A5), 64 * px,
                                    Modifier.width(56.dp)
                                        .border(BorderStroke(if (selected) 3.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else Color(0x22000000)))
                                        .clickable { paper = paper.choosingTemplate(t) }
                                        .semantics { contentDescription = templateName(t); role = Role.RadioButton; this.selected = selected }
                                        .testTag("template:" + t.raw),
                                )
                                Text(t.displayName, style = templateLabelStyle(), maxLines = 2, textAlign = TextAlign.Center,
                                    overflow = TextOverflow.Ellipsis, modifier = Modifier.fillMaxWidth())
                            }
                        }
                    }

                    Section("Color de hoja")
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        for (c in PaperColor.values()) {
                            val selected = paper.color == c
                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                Box(
                                    Modifier.size(40.dp).clip(CircleShape).background(Color(PaperPalette.colors(c).paper.argb))
                                        .border(BorderStroke(if (selected) 3.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else Color(0x33000000)), CircleShape)
                                        .clickable { paper = paper.with(color = c) }
                                        .semantics { contentDescription = c.displayName; role = Role.RadioButton; this.selected = selected }
                                        .testTag("paperColor:" + c.raw),
                                )
                                Text(c.displayName, style = MaterialTheme.typography.labelSmall)
                            }
                        }
                    }

                    MarginToggle(paper, Modifier.padding(top = 8.dp).testTag("newNotebook.margin")) { paper = it }

                    Section("Tamaño")
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        PaperSize.standard.forEachIndexed { i, s ->
                            SegmentedButton(paper.size == s, { paper = paper.with(size = s) }, SegmentedButtonDefaults.itemShape(i, PaperSize.standard.size)) {
                                Text(s.displayName)
                            }
                        }
                    }
                    Section("Orientación")
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        PaperOrientation.values().forEachIndexed { i, o ->
                            SegmentedButton(paper.orientation == o, { paper = paper.with(orientation = o) }, SegmentedButtonDefaults.itemShape(i, 2)) {
                                Text(o.displayName)
                            }
                        }
                    }
                }
                Spacer(Modifier.height(32.dp))
    }

    Dialog(onDismiss, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(if (editing != null) "Cambiar portada" else "Nueva libreta") },
                    navigationIcon = { TextButton(onDismiss) { Text("Cancelar") } },
                    actions = {
                        TextButton({ onCreate(title, cover, paper) }, Modifier.testTag("newNotebook.create")) {
                            Text(if (editing != null) "Aplicar" else "Crear")
                        }
                    },
                )
            },
            modifier = Modifier.imePadding(),
        ) { padding ->
            // Phones: one scrolling column. Foldables and tablets (600 dp and wider): the preview, title and title
            // toggle stay in a pane on the left while the choices scroll on the right (as the iPad sheet).
            val twoPane = widthClass() != WidthClass.COMPACT
            val previewWidth = if (twoPane) 180 else 120
            val summary: @Composable () -> Unit = {
                // Preview: the cover and the first page.
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterHorizontally)) {
                    CoverImage(
                        vm.render, cover, title.ifBlank { "Sin título" }, paper, (previewWidth + 20) * px, null,
                        Modifier.width(previewWidth.dp), description = "Vista previa de la portada",
                    )
                    if (editing == null) PaperPreview(vm.render, paper, (previewWidth + 20) * px, Modifier.width(previewWidth.dp).clip(RoundedCornerShape(4.dp)))
                }
                Spacer(Modifier.height(16.dp))
                if (editing == null) {
                    OutlinedTextField(
                        title, { title = it }, label = { Text("Título") }, singleLine = true,
                        modifier = Modifier.fillMaxWidth().testTag("newNotebook.title"),
                    )
                }
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.clickable { cover = cover.copy(showTitle = !cover.showTitle) }) {
                    Checkbox(cover.showTitle, { cover = cover.copy(showTitle = it) })
                    Text("Mostrar el título en la portada")
                }
            }
            if (twoPane) {
                Row(Modifier.fillMaxSize().padding(padding)) {
                    Column(
                        Modifier.width(if (widthClass() == WidthClass.EXPANDED) 440.dp else 300.dp).fillMaxHeight()
                            .verticalScroll(rememberScrollState()).padding(24.dp).testTag("newNotebook.summary"),
                    ) { summary() }
                    VerticalDivider()
                    Column(
                        Modifier.weight(1f).fillMaxHeight().verticalScroll(rememberScrollState()).padding(16.dp).testTag("newNotebook"),
                    ) { choices() }
                }
            } else {
                Column(
                    Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp).testTag("newNotebook"),
                ) {
                    summary()
                    choices()
                }
            }
        }
    }
}

@Composable
private fun Section(title: String) {
    Text(title, Modifier.padding(top = 20.dp, bottom = 8.dp), style = MaterialTheme.typography.titleSmall)
}
