package dev.lienzo.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.consumeEach
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Change-log observation (port of LienzoCore's `ChangeObserver`) as a cold [Flow]: each emission is a page
 * (at most `pageSize`) of new [Change]s after `since` (default: the latest seq when collection starts),
 * optionally only those affecting `boardId`. New rows are picked up immediately after in-process writes
 * ([ChangeNotifier]) and by polling `PRAGMA`-cheap `MAX(seq)` every `pollIntervalMs` (other processes).
 */
fun LienzoStore.changeFlow(
    since: Int? = null,
    boardId: String? = null,
    pollIntervalMs: Long = 200,
    pageSize: Int = 500,
): Flow<List<Change>> = channelFlow {
    var lastSeq = since ?: runCatching { latestSeq() }.getOrDefault(0)
    val wake = Channel<Unit>(Channel.CONFLATED)
    val path = location.path
    coroutineScope {
        val listener = launch {
            ChangeNotifier.changes.filter { it == path }.collect { wake.trySend(Unit) }
        }
        val ticker = launch {
            while (isActive) {
                wake.trySend(Unit)
                delay(pollIntervalMs)
            }
        }
        wake.consumeEach {
            val latest = runCatching { latestSeq() }.getOrNull() ?: return@consumeEach
            if (latest <= lastSeq) return@consumeEach
            while (true) {
                val page = runCatching { changes(since = lastSeq, limit = pageSize) }.getOrNull() ?: break
                val last = page.lastOrNull() ?: break
                lastSeq = maxOf(lastSeq, last.seq)
                val filtered = if (boardId == null) page else page.filter { boardId in it.affectedBoardIds }
                if (filtered.isNotEmpty()) send(filtered)
                if (page.size < pageSize) break
            }
        }
        listener.cancel()
        ticker.cancel()
    }
}.flowOn(Dispatchers.IO)

/**
 * Pull-style observer for callers without coroutines: [drain] returns every change after the last one seen
 * (filtered by `boardId`) and advances the cursor.
 */
class ChangeCursor(private val store: LienzoStore, since: Int? = null, val boardId: String? = null, val pageSize: Int = 500) {
    @Volatile
    var lastSeq: Int = since ?: runCatching { store.latestSeq() }.getOrDefault(0)
        private set

    @Synchronized
    fun drain(): List<Change> {
        val all = ArrayList<Change>()
        while (true) {
            val page = store.changes(since = lastSeq, limit = pageSize)
            val last = page.lastOrNull() ?: break
            lastSeq = maxOf(lastSeq, last.seq)
            all += if (boardId == null) page else page.filter { boardId in it.affectedBoardIds }
            if (page.size < pageSize) break
        }
        return all
    }
}
