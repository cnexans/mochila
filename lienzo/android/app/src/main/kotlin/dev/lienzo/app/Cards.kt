package dev.lienzo.app

import dev.lienzo.app.sync.SyncText
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.CheckBoxOutlineBlank
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.outlined.BrokenImage
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Language
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.SubcomposeAsyncImage
import coil.compose.SubcomposeAsyncImageContent
import dev.lienzo.core.ElementLook
import dev.lienzo.core.Item
import dev.lienzo.core.ItemKind
import dev.lienzo.core.look
import java.io.File

/** Text style of card bodies (14/20 as in the mockup). */
val CardText = TextStyle(fontSize = 14.sp, lineHeight = 20.sp)

/** Title of a link card: larger than the body text, so it leads the card. */
val LinkTitleText = TextStyle(fontSize = 17.sp, lineHeight = 22.sp)

/** Callbacks of interactive card content (links, wiki links, checklists, video). */
class CardCallbacks(
    val onToggleTask: (Item, Int) -> Unit,
    val onWikiLink: (String) -> Unit,
    val onUrl: (String) -> Unit,
    val onPlay: (Item) -> Unit,
    val onOpenExternal: (Item) -> Unit,
)

/** Inline markdown → styled text with clickable links and `[[wiki links]]`. */
@Composable
fun markdownText(src: String, onWikiLink: (String) -> Unit, onUrl: (String) -> Unit, linkColor: Color): AnnotatedString {
    val inline = remember(src) { MarkdownBlocks.inline(src) }
    return remember(inline, linkColor) {
        buildAnnotatedString {
            append(inline.text)
            for (s in inline.spans) {
                when (s.kind) {
                    MarkdownBlocks.SpanKind.BOLD -> addStyle(SpanStyle(fontWeight = FontWeight.SemiBold), s.start, s.end)
                    MarkdownBlocks.SpanKind.ITALIC -> addStyle(SpanStyle(fontStyle = FontStyle.Italic), s.start, s.end)
                    MarkdownBlocks.SpanKind.STRIKE -> addStyle(SpanStyle(textDecoration = TextDecoration.LineThrough), s.start, s.end)
                    MarkdownBlocks.SpanKind.CODE -> addStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = Color(0x1F808080)), s.start, s.end)
                    MarkdownBlocks.SpanKind.LINK, MarkdownBlocks.SpanKind.WIKI -> {
                        val target = s.target ?: continue
                        val wiki = s.kind == MarkdownBlocks.SpanKind.WIKI
                        addLink(
                            LinkAnnotation.Clickable(
                                tag = (if (wiki) "wiki:" else "url:") + target,
                                styles = TextLinkStyles(
                                    SpanStyle(color = linkColor, textDecoration = if (wiki) null else TextDecoration.Underline, fontWeight = if (wiki) FontWeight.Medium else null),
                                ),
                                linkInteractionListener = { if (wiki) onWikiLink(target) else onUrl(target) },
                            ),
                            s.start, s.end,
                        )
                    }
                }
            }
        }
    }
}

/** A note's markdown: headings, checklists (tap to toggle), lists, quotes, code. */
@Composable
fun NoteMarkdown(
    item: Item, callbacks: CardCallbacks, modifier: Modifier = Modifier,
    /** Text of the body; headings and code keep their proportion to it. */
    base: TextStyle = CardText,
    /** Shown when the note has no text. */
    placeholder: String = "Nota vacía",
) {
    val text = item.content.text ?: ""
    val blocks = remember(text) { MarkdownBlocks.parse(text) }
    val colors = LocalLienzoColors.current
    val onSurface = MaterialTheme.colorScheme.onSurface
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val ratio = base.fontSize.value / CardText.fontSize.value
    // Text follows the alignment of the style over the whole width.
    val wide = if (base.textAlign == TextAlign.Center) Modifier.fillMaxWidth() else Modifier
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (blocks.isEmpty() && placeholder.isNotEmpty()) {
            Text(placeholder, style = base, color = muted, fontStyle = FontStyle.Italic)
        }
        for (b in blocks) {
            when (b) {
                is MarkdownBlocks.Block.Heading -> Text(
                    markdownText(b.text, callbacks.onWikiLink, callbacks.onUrl, colors.reference),
                    style = base.copy(
                        fontSize = (when (b.level) { 1 -> 18.sp; 2 -> 16.sp; else -> 15.sp }) * ratio,
                        lineHeight = (when (b.level) { 1 -> 24.sp; 2 -> 22.sp; else -> 20.sp }) * ratio,
                        fontWeight = FontWeight.SemiBold,
                    ),
                    color = onSurface, modifier = wide,
                )
                is MarkdownBlocks.Block.Task -> Row(Modifier.padding(start = (b.indent * 14).dp), verticalAlignment = Alignment.Top) {
                    Icon(
                        if (b.checked) Icons.Filled.CheckBox else Icons.Filled.CheckBoxOutlineBlank,
                        contentDescription = if (b.checked) "Marcada" else "Sin marcar",
                        tint = if (b.checked) colors.selection else muted,
                        modifier = Modifier.padding(top = 1.dp).size(18.dp).clip(RoundedCornerShape(4.dp))
                            .clickable { callbacks.onToggleTask(item, b.line) }
                            .testTag("card.${item.id}.task.${b.line}"),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(
                        markdownText(b.text, callbacks.onWikiLink, callbacks.onUrl, colors.reference),
                        style = base.copy(textDecoration = if (b.checked) TextDecoration.LineThrough else null),
                        color = if (b.checked) muted else onSurface,
                    )
                }
                is MarkdownBlocks.Block.Bullet -> Row(Modifier.padding(start = (b.indent * 14).dp)) {
                    Text("•", style = base, color = muted, modifier = Modifier.width(14.dp))
                    Text(markdownText(b.text, callbacks.onWikiLink, callbacks.onUrl, colors.reference), style = base, color = onSurface)
                }
                is MarkdownBlocks.Block.Numbered -> Row(Modifier.padding(start = (b.indent * 14).dp)) {
                    Text("${b.number}.", style = base, color = muted, modifier = Modifier.padding(end = 4.dp))
                    Text(markdownText(b.text, callbacks.onWikiLink, callbacks.onUrl, colors.reference), style = base, color = onSurface)
                }
                is MarkdownBlocks.Block.Quote -> Row {
                    Box(Modifier.width(3.dp).height(20.dp).background(colors.cardBorder))
                    Spacer(Modifier.width(8.dp))
                    Text(markdownText(b.text, callbacks.onWikiLink, callbacks.onUrl, colors.reference), style = base, color = muted, fontStyle = FontStyle.Italic)
                }
                is MarkdownBlocks.Block.Paragraph -> Text(
                    markdownText(b.text, callbacks.onWikiLink, callbacks.onUrl, colors.reference), style = base, color = onSurface, modifier = wide,
                )
                is MarkdownBlocks.Block.Code -> Text(
                    b.text, style = base.copy(fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 17.sp, textAlign = TextAlign.Start), color = onSurface,
                    modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Color(0x14808080)).padding(6.dp),
                )
                is MarkdownBlocks.Block.Rule -> HorizontalDivider(Modifier.padding(vertical = 4.dp), color = colors.cardBorder)
            }
        }
    }
}

/** Image sources of a card that failed to load in this composition (the next candidate is tried). */
@Composable
private fun rememberFailed(item: Item) = remember(item.id, item.content.imageAssetId, item.content.imageURL, item.content.iconAssetId) { mutableStateListOf<Any>() }

/**
 * A preview image (stored copy first, then the web), cropped into its box. `onFailed` moves on to the next source;
 * `loadedTag` marks the node once pixels are on screen (instrumented tests check previews are really drawn).
 */
@Composable
private fun PreviewImage(source: Any, alignment: Alignment, loadedTag: String, onFailed: () -> Unit, modifier: Modifier = Modifier) {
    SubcomposeAsyncImage(
        model = source, contentDescription = null, contentScale = ContentScale.Crop, alignment = alignment, modifier = modifier,
        loading = { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { SmallSpinner() } },
        success = { SubcomposeAsyncImageContent(Modifier.testTag(loadedTag)) },
        error = { LaunchedEffect(source) { onFailed() } },
    )
}

@Composable
private fun SmallSpinner(size: Int = 18) {
    CircularProgressIndicator(Modifier.size(size.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f))
}

/**
 * Link card, per the mockups: preview image on top, then title, summary and the site ("GitHub · github.com"). The
 * image is the stored copy (`imageAssetId`: offline, after a `.lienzo` import), else the remote `imageURL`; without an
 * image the site icon (`iconAssetId`) sits next to the title. PDFs show the top of their first page and a "PDF" badge.
 * While the preview loads (`loading`) the image area shows a spinner, so the card appears at once with its final shape.
 */
@Composable
fun LinkCardContent(item: Item, title: String, files: (String) -> File?, loading: Boolean, modifier: Modifier = Modifier) {
    val c = item.content
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val failed = rememberFailed(item)
    val image = LinkDisplay.imageSources(item, files, LibraryConfig.remoteImages).firstOrNull { it !in failed }
    val icon = if (image == null && !loading) LinkDisplay.iconSource(item, files)?.takeIf { it !in failed } else null
    val pdf = LinkDisplay.isPdf(c)
    val area = Modifier.fillMaxWidth().aspectRatio(PREVIEW_ASPECT).background(Color(0x0F808080))
    Column(modifier) {
        if (image != null) {
            Box(area.clipToBounds()) {
                // A PDF shows the top of its first page (title, authors), a picture its centre.
                PreviewImage(
                    image, if (pdf) Alignment.TopCenter else Alignment.Center, "card.${item.id}.previewImage",
                    onFailed = { failed += image }, modifier = Modifier.fillMaxSize(),
                )
                if (pdf) {
                    Text(
                        "PDF", fontSize = 9.sp, fontWeight = FontWeight.Bold, color = Color.White,
                        modifier = Modifier.align(Alignment.BottomStart).padding(8.dp).clip(RoundedCornerShape(3.dp))
                            .background(Color(0xD9D32F2F)).padding(horizontal = 5.dp, vertical = 1.dp).testTag("card.${item.id}.pdfBadge"),
                    )
                }
            }
        } else if (loading) {
            Column(
                area.testTag("card.${item.id}.previewLoading").semantics { contentDescription = "Obteniendo vista previa" },
                verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                SmallSpinner(22)
                Text("Obteniendo vista previa…", style = CardText.copy(fontSize = 12.sp), color = muted)
            }
        }
        val titleText = @Composable {
            Text(
                LinkDisplay.title(c, title), style = LinkTitleText, fontWeight = FontWeight.SemiBold, maxLines = 3, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("card.${item.id}.title"),
            )
        }
        val site = @Composable { glyph: Boolean ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (glyph) {
                    Icon(if (pdf) Icons.Outlined.PictureAsPdf else Icons.Outlined.Language, null, tint = muted, modifier = Modifier.size(13.dp))
                    Spacer(Modifier.width(4.dp))
                }
                Text(LinkDisplay.siteText(c), style = CardText.copy(fontSize = 12.sp, lineHeight = 16.sp), color = muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Column(Modifier.padding(start = 14.dp, end = 14.dp, top = 10.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (icon != null) {
                Row(verticalAlignment = Alignment.Top) {
                    Box(
                        Modifier.size(34.dp).clip(RoundedCornerShape(8.dp)).background(Color(0x0F808080))
                            .border(0.5.dp, LocalLienzoColors.current.cardBorder, RoundedCornerShape(8.dp)),
                    ) {
                        SubcomposeAsyncImage(
                            model = icon, contentDescription = "Icono del sitio", contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize().padding(4.dp),
                            success = { SubcomposeAsyncImageContent(Modifier.testTag("card.${item.id}.siteIcon")) },
                            error = { LaunchedEffect(icon) { failed += icon } },
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        titleText()
                        site(false)
                    }
                }
            } else {
                titleText()
            }
            c.summary?.trim()?.takeIf { it.isNotEmpty() }?.let {
                Text(it, style = CardText.copy(fontSize = 13.sp, lineHeight = 18.sp), color = muted, maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
            if (icon == null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f, fill = false)) { site(true) }
                    if (loading && image != null) {
                        Spacer(Modifier.width(6.dp))
                        Box(Modifier.testTag("card.${item.id}.previewLoading")) { SmallSpinner(11) }
                    }
                }
            }
        }
    }
}

/** Width / height of link preview images (Open Graph's 1.91:1; the core estimates `w × 0.52` for the image). */
const val PREVIEW_ASPECT = 1.91f

/**
 * YouTube card: thumbnail with a play button (inline player) and title, then "YouTube · <channel>" and "Abrir en
 * YouTube". The thumbnail is the stored copy (`imageAssetId`), else `imageURL` / the standard thumbnail of the id.
 */
@Composable
fun VideoCardContent(item: Item, title: String, callbacks: CardCallbacks, files: (String) -> File?, loading: Boolean, modifier: Modifier = Modifier) {
    val c = item.content
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val failed = rememberFailed(item)
    val thumb = LinkDisplay.imageSources(item, files, LibraryConfig.remoteImages).firstOrNull { it !in failed }
    Column(modifier) {
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Color(0xFF1F1F22)).clipToBounds(), contentAlignment = Alignment.Center) {
            if (thumb != null) {
                PreviewImage(thumb, Alignment.Center, "card.${item.id}.previewImage", onFailed = { failed += thumb }, modifier = Modifier.fillMaxSize())
            }
            Box(
                Modifier.size(width = 56.dp, height = 40.dp).clip(RoundedCornerShape(10.dp)).background(Color(0xFFE4252B))
                    .clickable { callbacks.onPlay(item) }.testTag("card.${item.id}.play"),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Filled.PlayArrow, contentDescription = "Reproducir", tint = Color.White, modifier = Modifier.size(28.dp))
            }
        }
        Column(Modifier.padding(horizontal = 12.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                LinkDisplay.title(c, title), style = CardText, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("card.${item.id}.title"),
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    LinkDisplay.videoSource(c), style = CardText.copy(fontSize = 12.sp), color = muted, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (loading) {
                    Box(Modifier.padding(horizontal = 4.dp).testTag("card.${item.id}.previewLoading")) { SmallSpinner(11) }
                }
                Row(
                    Modifier.clip(RoundedCornerShape(12.dp)).clickable { callbacks.onOpenExternal(item) }
                        .padding(horizontal = 6.dp, vertical = 2.dp).testTag("card.${item.id}.openExternal"),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Abrir en YouTube", style = CardText.copy(fontSize = 12.sp), color = LocalLienzoColors.current.reference)
                    Spacer(Modifier.width(2.dp))
                    Icon(Icons.AutoMirrored.Filled.OpenInNew, null, tint = LocalLienzoColors.current.reference, modifier = Modifier.size(12.dp))
                }
            }
        }
    }
}

@Composable
fun ImageCardContent(item: Item, file: File?, modifier: Modifier = Modifier) {
    // Cards without a height (an SVG from the Mac: the cores know no pixel size for it) take the picture's own
    // proportions once it has loaded.
    var loadedAspect by remember(file) { mutableStateOf<Float?>(null) }
    val aspect = item.h?.let { h -> if (h > 0) (item.w / h).toFloat() else null } ?: loadedAspect ?: (4f / 3f)
    Column(modifier) {
        SubcomposeAsyncImage(
            model = file, contentDescription = item.content.title ?: "Imagen", contentScale = ContentScale.Crop,
            modifier = Modifier.fillMaxWidth().aspectRatio(aspect.coerceIn(0.1f, 10f)).testTag("card.${item.id}.image"),
            onSuccess = { state ->
                val size = state.painter.intrinsicSize
                if (size.isSpecified && size.width > 0 && size.height > 0) loadedAspect = size.width / size.height
            },
            success = { SubcomposeAsyncImageContent(Modifier.testTag("card.${item.id}.imageLoaded")) },
            error = {
                Box(Modifier.fillMaxSize().background(Color(0x14808080)).testTag("card.${item.id}.imageError"), contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.BrokenImage, "Imagen no disponible", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            },
        )
        item.content.title?.takeIf { it.isNotBlank() }?.let {
            Text(it, style = CardText.copy(fontSize = 13.sp), maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
        }
    }
}

@Composable
/**
 * A sub-board card. [outOfSelection]: sync left the sub-board out of this device's selection (PRD «First use»): the
 * card says so and how to extend the selection; the board is never fetched silently. [onExtendSelection] («Ampliar
 * selección», as on Apple) opens the selection of the pair that offers it; without it the card shows a static hint.
 */
fun BoardCardContent(
    info: BoardCardInfo?, title: String, modifier: Modifier = Modifier, outOfSelection: Boolean = false,
    onExtendSelection: (() -> Unit)? = null,
) {
    val colors = LocalLienzoColors.current
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Column(modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        // 2×2 preview of the sub-board's first cards.
        val preview = info?.preview.orEmpty()
        Column(Modifier.fillMaxWidth().height(64.dp).clip(RoundedCornerShape(8.dp)).background(colors.canvas).padding(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (preview.isEmpty()) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.Dashboard, null, tint = muted, modifier = Modifier.size(22.dp))
                }
            } else {
                for (row in preview.chunked(2)) {
                    Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        for (p in row) {
                            Box(Modifier.weight(1f).fillMaxSize().clip(RoundedCornerShape(4.dp)).background(if (p.look == ElementLook.STICKY) colors.sticky(p.color) else colors.tint(p.color)).border(0.5.dp, colors.cardBorder, RoundedCornerShape(4.dp)).padding(horizontal = 4.dp)) {
                                Text(p.intrinsicTitle ?: "", style = TextStyle(fontSize = 8.sp, lineHeight = 10.sp), maxLines = 2, overflow = TextOverflow.Ellipsis, color = muted)
                            }
                        }
                        if (row.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
            }
        }
        Text(info?.title ?: title, style = CardText, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(
            when {
                outOfSelection -> SyncText.OUT_OF_SELECTION
                info?.exists == false -> "Tablero eliminado"
                else -> "Sub-tablero · " + Formatting.plural(info?.itemCount ?: 0, "tarjeta", "tarjetas")
            },
            style = CardText.copy(fontSize = 12.sp), color = muted,
            modifier = if (outOfSelection) Modifier.testTag("card.outOfSelection") else Modifier,
        )
        if (outOfSelection) ExtendSelection(onExtendSelection, muted)
    }
}

@Composable
/** A reference card. [outOfSelection] and [onExtendSelection] as in [BoardCardContent]: the target is outside this device's selection. */
fun RefCardContent(
    info: RefInfo?, title: String, modifier: Modifier = Modifier, outOfSelection: Boolean = false,
    onExtendSelection: (() -> Unit)? = null,
) {
    val colors = LocalLienzoColors.current
    Column(modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("↗ REFERENCIA", style = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.6.sp), color = colors.reference)
        Text(info?.title ?: title, style = CardText, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(
            when {
                outOfSelection -> SyncText.OUT_OF_SELECTION
                info?.exists == false -> "Destino no encontrado"
                else -> info?.path ?: ""
            },
            style = CardText.copy(fontSize = 12.sp), color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = if (outOfSelection) Modifier.testTag("card.outOfSelection") else Modifier,
        )
        if (outOfSelection) ExtendSelection(onExtendSelection, MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** «Ampliar selección» under an out-of-selection card, or the static hint when there is no pair to extend. */
@Composable
private fun ExtendSelection(onExtend: (() -> Unit)?, muted: Color) {
    if (onExtend == null) {
        Text(SyncText.EXTEND_SELECTION, style = CardText.copy(fontSize = 11.sp), color = muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
    } else {
        Text(
            SyncText.EXTEND_SELECTION_ACTION, style = CardText.copy(fontSize = 12.sp), fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable(onClick = onExtend).padding(vertical = 4.dp).testTag("card.extendSelection"),
        )
    }
}

/** Dashed blue border of reference cards. */
@Composable
fun DashedBorder(color: Color, radius: Float, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        drawRoundRect(
            color = color, cornerRadius = CornerRadius(radius * density),
            style = Stroke(width = 1.5f * density, pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f * density, 4f * density))),
        )
    }
}

/** Header of a column card (its cards are laid out by the canvas below it). */
@Composable
fun ColumnHeader(title: String, count: Int, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().height(ColumnHeaderHeight.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = CardText, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Text("$count", style = CardText.copy(fontSize = 12.sp), color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Fallback for kinds this build does not know (future core versions). */
@Composable
fun UnknownCardContent(kind: ItemKind, title: String) {
    Text("$title (${kind.raw})", style = CardText, modifier = Modifier.padding(12.dp))
}

const val ColumnHeaderHeight = 44
