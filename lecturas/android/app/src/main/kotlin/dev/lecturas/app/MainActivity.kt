package dev.lecturas.app

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.core.content.IntentCompat
import dev.lecturas.core.Locator

/**
 * One activity: the library, and the reader over it. Files arrive through «Abrir con» (VIEW), «Compartir → Lecturas»
 * (SEND / SEND_MULTIPLE) and the system picker; the reader's book and position survive recreation and process death
 * (the open book id is saved state; the position is in the library).
 */
class MainActivity : ComponentActivity() {
    private val library: LibraryModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) handle(intent)
        setContent {
            LecturasTheme {
                var openId by rememberSaveable { mutableStateOf<String?>(null) }
                var openLocator by rememberSaveable { mutableStateOf<String?>(null) }
                var openQuery by rememberSaveable { mutableStateOf<String?>(null) }
                val open = openId
                BackHandler(open != null) { openId = null }
                AnimatedContent(open, transitionSpec = { fadeIn() togetherWith fadeOut() }, label = "screen") { id ->
                    if (id == null) {
                        LibraryScreen(library) { r ->
                            openLocator = r.locator?.jsonText
                            openQuery = r.query
                            openId = r.bookId
                        }
                    } else {
                        ReaderScreen(
                            bookId = id,
                            start = openLocator?.let { runCatching { Locator.fromJsonText(it) }.getOrNull() },
                            query = openQuery,
                            onClose = { openId = null; openLocator = null; openQuery = null },
                            onStartUsed = { openLocator = null },
                        )
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent?) {
        val uris = urisOf(intent ?: return)
        if (uris.isNotEmpty()) library.import(uris)
    }

    companion object {
        fun urisOf(intent: Intent): List<Uri> = when (intent.action) {
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java) ?: emptyList()
            else -> emptyList()
        }
    }
}
