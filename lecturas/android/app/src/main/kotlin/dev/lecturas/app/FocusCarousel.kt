package dev.lecturas.app

import android.provider.Settings
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Info
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.ui.semantics.onClick
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.calculateTargetValue
import androidx.compose.animation.core.exponentialDecay
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.zIndex
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Book
import dev.lecturas.core.FocusTint
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.sign

/**
 * The Focus carousel (docs/SPEC.md «Library UI», mockup Android): the focused cover large in the center with a white
 * outline, neighbours rotated in 3D around the vertical axis (±44° at 71 %, then ±52° at 59 % and 70 % opacity), the
 * area behind tinted with the focused book's cover color (cross-fade 250 ms). A drag or fling moves it with momentum and
 * snaps to one book. Tap a side cover to focus it, tap the focused cover to read, or long press for details.
 * Only the visible ±4 covers are composed. Reduce Motion: no rotation, neighbours flat and dimmed.
 */
@Composable
fun FocusCarousel(
    books: List<Book>,
    focusedId: String?,
    onFocus: (String) -> Unit,
    onFicha: (Book) -> Unit,
    onRead: (Book) -> Unit,
    modifier: Modifier = Modifier,
    wide: Boolean = false,
    /** The height the carousel may fill (below the chips): covers shrink so «Leer» / «Ficha» stay above the fold. */
    available: Dp = Dp.Unspecified,
) {
    if (books.isEmpty()) return
    val context = LocalContext.current
    val reduceMotion = remember {
        runCatching { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }.getOrDefault(false)
    }
    val start = books.indexOfFirst { it.id == focusedId }.coerceAtLeast(0)
    val position = remember { Animatable(start.toFloat()) }
    val scope = rememberCoroutineScope()
    val index = position.value.roundToInt().coerceIn(0, books.size - 1)
    val focused = books[index]
    LaunchedEffect(index) { onFocus(books[index].id) }
    LaunchedEffect(focusedId, books.size) {
        val i = books.indexOfFirst { it.id == focusedId }
        if (i >= 0 && i != position.value.roundToInt() && !position.isRunning) position.snapTo(i.toFloat())
        if (position.value > books.size - 1) position.snapTo((books.size - 1).toFloat())
    }
    fun go(to: Int) {
        scope.launch { position.animateTo(to.coerceIn(0, books.size - 1).toFloat(), spring(dampingRatio = 0.86f, stiffness = 380f)) }
    }
    val tint by animateColorAsState(hexColor(FocusTint.background(focused.coverColor)), tween(250), label = "tint")

    BoxWithConstraints(modifier.background(tint)) {
        val density = LocalDensity.current
        // 220 × 316 dp (phones) / 254 × 364 (large screens).
        val base = if (wide) 254.dp else 220.dp
        val stackedFit = if (available != Dp.Unspecified) (available - DETAILS_HEIGHT - 72.dp) / 1.4364f else base
        val besideFit = if (available != Dp.Unspecified) (available - 52.dp - 12.dp) / 1.4364f else base
        // A wide area too short for the cover with the details below it (a phone in landscape, review round 2; a tablet
        // in landscape, review round 3: the cover was 128 dp wide instead of 254): the details go beside the covers and
        // the covers take the height — cover, title and buttons all visible at once, as the iPad mockup.
        val besideDetails = available != Dp.Unspecified && maxWidth > available * 1.4f && stackedFit < base && besideFit > stackedFit
        val fit = if (besideDetails) besideFit else stackedFit
        val coverW = minOf(base, fit).coerceAtLeast(if (besideDetails) 96.dp else 132.dp)
        val coverH = coverW * 1.4364f
        val widthPx = with(density) { maxWidth.toPx() }
        val itemPx = with(density) { coverW.toPx() } * 0.62f
        val side = if (wide) 2 else 1
        val coversModifier = if (besideDetails) Modifier.fillMaxWidth(0.56f) else Modifier.fillMaxWidth()
        // The tinted area reaches the bottom of the screen (tall phones): its content sits in the middle.
        val layout: @Composable (@Composable () -> Unit) -> Unit = { content ->
            if (besideDetails) Row(Modifier.fillMaxWidth().heightIn(min = minHeight), verticalAlignment = Alignment.CenterVertically) { content() }
            else Column(
                Modifier.fillMaxWidth().heightIn(min = minHeight),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center,
            ) { content() }
        }
        layout {
            Box(
                coversModifier
                    .height(coverH + 52.dp)
                    .clipToBounds()
                    .testTag("focus-carousel")
                    .semantics {
                        contentDescription = "Carrusel de libros"
                        stateDescription = BookText.accessibility(focused)
                        progressBarRangeInfo = ProgressBarRangeInfo(index.toFloat(), 0f..(books.size - 1).coerceAtLeast(1).toFloat(), books.size)
                        setProgress("Elegir libro") { v -> go(v.roundToInt()); true }
                        onClick("Leer") { onRead(focused); true }
                        customActions = listOf(
                            CustomAccessibilityAction("Libro siguiente") { go(index + 1); true },
                            CustomAccessibilityAction("Libro anterior") { go(index - 1); true },
                            CustomAccessibilityAction("Abrir la ficha") { onFicha(focused); true },
                            CustomAccessibilityAction("Leer") { onRead(focused); true },
                        )
                    }
                    .pointerInput(books.size) {
                        val tracker = VelocityTracker()
                        detectHorizontalDragGestures(
                            onDragStart = { tracker.resetTracking(); scope.launch { position.stop() } },
                            onDragEnd = {
                                val v = -tracker.calculateVelocity().x / itemPx
                                scope.launch {
                                    val target = exponentialDecay<Float>(frictionMultiplier = 2.2f).calculateTargetValue(position.value, v)
                                    val snapped = target.roundToInt().coerceIn(0, books.size - 1)
                                    position.animateTo(snapped.toFloat(), spring(dampingRatio = 0.9f, stiffness = 260f), initialVelocity = v)
                                }
                            },
                            onDragCancel = { go(position.value.roundToInt()) },
                        ) { change, dx ->
                            tracker.addPosition(change.uptimeMillis, change.position)
                            change.consume()
                            scope.launch { position.snapTo((position.value - dx / itemPx).coerceIn(-0.4f, books.size - 0.6f)) }
                        }
                    },
                contentAlignment = Alignment.TopCenter,
            ) {
                val pos = position.value
                val lo = (floor(pos).toInt() - 4).coerceAtLeast(0)
                val hi = (floor(pos).toInt() + 4).coerceAtMost(books.size - 1)
                // Farther covers first so the focused one is drawn on top.
                val order = (lo..hi).sortedByDescending { abs(it - pos) }
                for (i in order) {
                    val d = i - pos
                    val ad = abs(d)
                    if (ad > side + 1.2f) continue
                    val book = books[i]
                    val first = coverW.value * (if (wide) 0.78f else 0.74f)
                    val next = coverW.value * (if (wide) 0.46f else 0.4f)
                    val x = if (ad <= 1f) d * first else sign(d) * (first + (ad - 1f) * next)
                    val scale = if (ad <= 1f) 1f - 0.29f * ad else 0.71f - 0.12f * (ad - 1f).coerceAtMost(1f)
                    val rot = if (reduceMotion) 0f else if (ad <= 1f) -44f * d else -sign(d) * (44f + 8f * (ad - 1f).coerceAtMost(1f))
                    val alpha = when {
                        ad <= 1f -> 1f - (if (reduceMotion) 0.35f else 0f) * ad
                        else -> (1f - 0.3f * (ad - 1f).coerceAtMost(1f)) * (1f - ((ad - side).coerceAtLeast(0f) / 1.2f)).coerceIn(0f, 1f)
                    }
                    Box(
                        Modifier
                            // Nearer covers over farther ones, explicitly (composition order alone let the +2 cover
                            // paint over the +1 once shadows were involved, review round 2).
                            .zIndex(-ad)
                            .padding(top = 20.dp)
                            .size(coverW, coverH)
                            .graphicsLayer {
                                translationX = x.dp.toPx()
                                scaleX = scale
                                scaleY = scale
                                rotationY = rot
                                this.alpha = alpha
                                // The mockup's `perspective: 900px` (CSS px = dp). Compose multiplies the camera distance by
                                // the density and the renderer counts it in 72-per-inch units, so 900 dp = 900 / 72 (12.5).
                                // (900 × density / 72 put the camera three times farther: covers looked flat, round 2.)
                                cameraDistance = FOCUS_CAMERA_DISTANCE
                            }
                            .then(if (ad < 0.5f) Modifier.border(3.dp, Color.White.copy(alpha = 0.9f), RoundedCornerShape(9.dp)).padding(6.dp) else Modifier)
                            .shadow(if (ad < 0.5f) 18.dp else 8.dp, RoundedCornerShape(topStart = 3.dp, bottomStart = 3.dp, topEnd = 7.dp, bottomEnd = 7.dp))
                            .pointerInput(book.id, i == index) {
                                detectTapGestures(
                                    onLongPress = { onFicha(book) },
                                    onTap = { if (i == index) onRead(book) else go(i) },
                                )
                            },
                    ) {
                        CoverImage(book, coverW, Modifier.fillMaxSize(), describe = false)
                        if (i == index) {
                            IconButton(onClick = { onFicha(book) }, modifier = Modifier.align(Alignment.TopEnd)
                                .background(Color.Black.copy(alpha = 0.65f), androidx.compose.foundation.shape.CircleShape)) {
                                Icon(Icons.Default.Info, "Ficha del libro", tint = Color.White)
                            }
                        }
                    }
                }
            }
            FocusDetails(focused, index, books.size, onFicha, onRead, if (besideDetails) Modifier.padding(end = 8.dp) else Modifier)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FocusDetails(book: Book, index: Int, count: Int, onFicha: (Book) -> Unit, onRead: (Book) -> Unit, modifier: Modifier = Modifier) {
    Column(modifier.fillMaxWidth().padding(horizontal = 24.dp).testTag("focus-details"), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            book.title, color = Color.White, fontFamily = Fonts.StixSemiBold, fontSize = 22.sp, textAlign = TextAlign.Center,
            maxLines = 2, overflow = TextOverflow.Ellipsis,
        )
        val ay = BookText.authorYear(book)
        if (ay.isNotEmpty()) Text(ay, color = Color.White.copy(alpha = 0.85f), fontSize = 14.sp, fontFamily = Fonts.Inter, maxLines = 1,
            overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
        // The chips wrap (mockup: flex-wrap), never «Sin a…».
        FlowRow(
            Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            GlassTag(book.category.singularName)
            GlassTag(BookText.pagesAndLength(book))
            book.tags.firstOrNull()?.let { GlassTag(it) }
            GlassTag(BookText.readState(book))
        }
        Row(Modifier.padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(
                onClick = { onRead(book) }, colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = Color(0xFF1D1D1F)),
                modifier = Modifier.height(44.dp),
            ) { Text(BookText.readButton(book), fontFamily = Fonts.InterSemiBold, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            OutlinedButton(
                onClick = { onFicha(book) }, modifier = Modifier.height(44.dp),
                border = androidx.compose.foundation.BorderStroke(1.dp, Color.White.copy(alpha = 0.5f)),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White),
            ) { Text("Ficha", fontFamily = Fonts.InterMedium, fontSize = 15.sp) }
        }
        Spacer(Modifier.height(12.dp))
        Text("deslizá para ver más · ${index + 1} de $count", color = Color.White.copy(alpha = 0.7f), fontSize = 12.sp, fontFamily = Fonts.Inter)
    }
}

/** The carousel's perspective (Compose camera-distance units): the mockup's CSS `perspective: 900px`. */
const val FOCUS_CAMERA_DISTANCE = 900f / 72f

/** Title, author, chips, buttons and the corner text below the covers (for fitting the covers to the height). */
private val DETAILS_HEIGHT = 200.dp
