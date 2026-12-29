package dev.lienzo.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddBox
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import dev.lienzo.core.BoardListEntry

/**
 * Inline markdown editor of a note card. Typing `[[` lists boards (title, then path) plus "Crear sub-tablero";
 * choosing one writes `[[Title]]` (the path when titles repeat). The edit is committed when focus leaves
 * (`onDone`); when the app goes to the background (`ON_STOP`) the text typed so far is saved (`onSaveDraft`)
 * and the editor stays open, so nothing is lost if the system kills the process or the user swipes it away.
 */
@Composable
fun NoteEditor(
    itemId: String,
    initial: String,
    boards: List<BoardListEntry>,
    currentBoardId: String,
    onDone: (String) -> Unit,
    /** Saves the current text without ending the edit (the app went to the background). */
    onSaveDraft: (String) -> Unit,
    /** Creates a sub-board of the current board for the autocomplete's "Crear sub-tablero"; returns the link target. */
    onCreateSubBoard: (String, (String?) -> Unit) -> Unit,
    modifier: Modifier = Modifier,
    style: TextStyle = CardText,
    placeholder: String = "Escribe… ([[ enlaza un tablero)",
) {
    var value by rememberSaveable(itemId, stateSaver = TextFieldValue.Saver) {
        mutableStateOf(TextFieldValue(initial, TextRange(initial.length)))
    }
    val focus = remember { FocusRequester() }
    var hadFocus by remember { mutableStateOf(false) }
    var finished by remember(itemId) { mutableStateOf(false) }
    val done by rememberUpdatedState(onDone)
    val saveDraft by rememberUpdatedState(onSaveDraft)
    val text by rememberUpdatedState(value.text)
    val colors = LocalLienzoColors.current

    LaunchedEffect(itemId) { focus.requestFocus() }

    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, itemId) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP && !finished) saveDraft(text)
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    val query = WikiAutocomplete.query(value.text, value.selection.end)
    val suggestions = remember(query, boards) {
        query?.let { WikiAutocomplete.suggestions(boards, it.text, excludeBoardId = null) } ?: emptyList()
    }

    fun insert(target: String) {
        val q = WikiAutocomplete.query(value.text, value.selection.end) ?: return
        val (text, cursor) = WikiAutocomplete.complete(value.text, value.selection.end, q, target)
        value = TextFieldValue(text, TextRange(cursor))
    }

    Column(modifier) {
        BasicTextField(
            value = value,
            onValueChange = { value = it },
            textStyle = style.copy(color = MaterialTheme.colorScheme.onSurface),
            cursorBrush = SolidColor(colors.selection),
            modifier = Modifier.fillMaxWidth().focusRequester(focus)
                .onFocusChanged { f ->
                    if (f.isFocused) hadFocus = true
                    else if (hadFocus && !finished) {
                        finished = true
                        done(value.text)
                    }
                }
                .testTag("note.editor"),
            decorationBox = { inner ->
                if (value.text.isEmpty()) {
                    Text(placeholder, Modifier.fillMaxWidth(), style = style, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                inner()
            },
        )
        if (query != null) {
            Popup(offset = IntOffset(0, 8), properties = PopupProperties(focusable = false)) {
                Surface(
                    shape = RoundedCornerShape(12.dp), tonalElevation = 3.dp, shadowElevation = 6.dp,
                    modifier = Modifier.widthIn(min = 220.dp, max = 320.dp).testTag("wikiAutocomplete"),
                ) {
                    Column(Modifier.padding(vertical = 6.dp)) {
                        for (e in suggestions) {
                            Row(
                                Modifier.fillMaxWidth().clickable { insert(WikiAutocomplete.linkTarget(e, boards)) }
                                    .padding(horizontal = 12.dp, vertical = 8.dp).testTag("wiki.option.${e.board.id}"),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.Dashboard, null, modifier = Modifier.size(18.dp), tint = colors.reference)
                                Spacer(Modifier.width(10.dp))
                                Column {
                                    Text(e.board.title, style = CardText, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(e.path, style = CardText.copy(fontSize = 11.sp, lineHeight = 14.sp), color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                        }
                        val typed = query.text.substringBefore('#').trim()
                        // A path query (`a/b`) names an existing board: it cannot be a new board's title.
                        if (UserErrors.isValidBoardTitle(typed) && boards.none { it.board.title.equals(typed, ignoreCase = true) && it.board.parentId == currentBoardId }) {
                            Row(
                                Modifier.fillMaxWidth().clickable {
                                    onCreateSubBoard(typed) { target -> if (target != null) insert(target) }
                                }.padding(horizontal = 12.dp, vertical = 8.dp).testTag("wiki.create"),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.AddBox, null, modifier = Modifier.size(18.dp), tint = colors.selection)
                                Spacer(Modifier.width(10.dp))
                                Text("Crear sub-tablero «$typed»", style = CardText, color = colors.selection)
                            }
                        }
                        if (suggestions.isEmpty() && typed.isEmpty()) {
                            Text("Sin tableros", style = CardText, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(12.dp))
                        }
                    }
                }
            }
        }
    }
}

/** Small "Listo" chip shown above a card while it is being edited. */
@Composable
fun EditingChip(onDone: () -> Unit, modifier: Modifier = Modifier) {
    val colors = LocalLienzoColors.current
    Text(
        "Listo",
        color = colors.selection, fontWeight = FontWeight.Medium, fontSize = 13.sp,
        modifier = modifier.background(MaterialTheme.colorScheme.surface, RoundedCornerShape(12.dp))
            .border(1.dp, colors.selection, RoundedCornerShape(12.dp))
            .clickable(onClick = onDone).padding(horizontal = 10.dp, vertical = 3.dp).testTag("note.done"),
    )
}
