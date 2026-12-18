package dev.mochila.sync

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import java.util.concurrent.atomic.AtomicInteger

/** Time for the session engine (display stamps and the idle timer). Swift twin: `SyncClock`. */
interface SyncClock {
    fun nowMillis(): Long
    suspend fun sleep(millis: Long)
}

class SyncSystemClock : SyncClock {
    override fun nowMillis() = System.currentTimeMillis()
    override suspend fun sleep(millis: Long) = delay(millis)
}

/** A clock that only moves when [advance] is called. Swift twin: `SyncManualClock`. */
class SyncManualClock(startMillis: Long = 1_800_000_000_000) : SyncClock {
    private var current = startMillis
    private val sleepers = ArrayList<Pair<Long, CompletableDeferred<Unit>>>()

    @Synchronized
    override fun nowMillis() = current

    val sleeperCount: Int @Synchronized get() = sleepers.size

    override suspend fun sleep(millis: Long) {
        val d = CompletableDeferred<Unit>()
        synchronized(this) { sleepers += (current + millis) to d }
        try {
            d.await()
        } finally {
            synchronized(this) { sleepers.removeAll { it.second === d } }
        }
    }

    fun advance(millis: Long) {
        val due = synchronized(this) {
            current += millis
            sleepers.filter { it.first <= current }.also { list -> sleepers.removeAll { it in list } }
        }
        due.forEach { it.second.complete(Unit) }
    }
}

/** Deterministic UUIDs: SHA-256 of `prefix + n`, n = 1, 2, … Swift twin: `SyncSequentialIDs`. */
class SyncSequentialIds(private val prefix: String) {
    private val n = AtomicInteger(0)
    fun next(): WireUuid = SyncIds.label(prefix + n.incrementAndGet())
}

object SyncIds {
    /** The first 32 hex digits of SHA-256(label) as a UUID (the corpus labelling rule). */
    fun label(label: String): WireUuid {
        val h = Sha256Hex.digest(label.toByteArray()).value
        return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
    }

    /** The operation ID of a plan: stable for the same sender, document, base, head and mode. */
    fun plan(author: WireUuid, doc: WireUuid, base: WireUuid?, head: WireUuid, mode: SyncPlanMode): WireUuid =
        label("plan:${author.value}:${doc.value}:${base?.value ?: "-"}:${head.value}:${mode.wire}")

    /** The all-zero UUID: SCOPE and DONE use it when this device holds no agreement with the peer. */
    val NONE = WireUuid("00000000-0000-0000-0000-000000000000")
}

/** Wraps a transport and injects faults for tests. Swift twin: `SyncFaultTransport`. */
class SyncFaultTransport(val inner: SyncTransport, var faults: Faults = Faults()) : SyncTransport {
    data class Faults(
        val closeBeforeSend: Int? = null,
        val corruptBinary: Int? = null,
        val closeBeforeType: SyncMessageType? = null,
        val closeBeforeBinary: Int? = null,
        val rewrite: ((SyncMessage) -> SyncMessage)? = null,
        val closeWhen: ((SyncFrame) -> Boolean)? = null,
        val delayMillis: Long = 0,
    )

    private var sent = 0
    private var binaries = 0
    private val frames = ArrayList<SyncFrame>()
    val log: List<SyncFrame> @Synchronized get() = frames.toList()

    override val role get() = inner.role
    override val peerPin get() = inner.peerPin

    override suspend fun send(frame: SyncFrame) {
        if (faults.delayMillis > 0) delay(faults.delayMillis)
        var out = frame
        val rewrite = faults.rewrite
        if (frame.kind == SyncFrameKind.JSON && rewrite != null) {
            runCatching { SyncMessageCodec.decode(frame.body) }.getOrNull()?.let { out = SyncMessageCodec.frame(rewrite(it)) }
        }
        val action = synchronized(this) {
            val index = sent++
            when {
                faults.closeBeforeSend == index -> 1
                faults.closeWhen?.invoke(frame) == true -> 1
                frame.kind == SyncFrameKind.JSON && faults.closeBeforeType != null &&
                    runCatching { SyncMessageCodec.decode(frame.body).type }.getOrNull() == faults.closeBeforeType -> 1
                frame.kind == SyncFrameKind.BINARY -> {
                    val b = binaries++
                    if (faults.closeBeforeBinary == b) 1 else if (faults.corruptBinary == b) 2 else 0
                }
                else -> 0
            }
        }
        if (action == 1) {
            inner.close()
            throw SyncTransportException.Closed()
        }
        if (action == 2) {
            val body = frame.body
            body[0] = (body[0].toInt() xor 1).toByte()
            out = SyncFrame(SyncFrameKind.BINARY, body)
        }
        inner.send(out)
        synchronized(this) { frames += out }
    }

    override suspend fun receive() = inner.receive()
    override fun close() = inner.close()
}

/**
 * Frames on their way to the peer, written in order by one writer coroutine, so the engine never blocks in send while
 * the peer is blocked sending to it. Swift twin: `SyncOutbox`, which documents the rules.
 */
internal class SyncOutbox(private val transport: SyncTransport, private val scope: CoroutineScope) {
    private val queue = Channel<Pair<SyncFrame?, CompletableDeferred<Unit>?>>(Channel.UNLIMITED)
    private val written = MutableStateFlow(0L)

    @Volatile private var failure: Exception? = null

    private val posted = java.util.concurrent.atomic.AtomicLong(0)

    /** Frames written so far. */
    val progress: Long get() = written.value

    /** True while frames wait to be written and the writer has not failed. */
    val backlogged: Boolean get() = failure == null && written.value < posted.get()

    // Unconfined: an idle writer writes a posted frame right away, on the poster's thread, until the transport
    // suspends (a full socket buffer); the poster never waits for that.
    private val writer: Job = scope.launch(Dispatchers.Unconfined) {
        for ((frame, done) in queue) {
            if (failure == null) {
                if (frame == null) {
                    done?.complete(Unit)
                    continue
                }
                try {
                    transport.send(frame)
                    written.value = written.value + 1
                    done?.complete(Unit)
                    continue
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    failure = e
                }
            }
            done?.completeExceptionally(failure!!)
        }
    }

    /** Queues a frame; [done] completes once it is written. Throws the writer's failure once the transport failed. */
    fun post(frame: SyncFrame, done: CompletableDeferred<Unit>? = null) {
        failure?.let { throw it }
        posted.incrementAndGet()
        queue.trySend(frame to done)
    }

    /**
     * Waits until [done] completes. Throws the writer's failure, or [SyncTransportException.TimedOut] once no frame
     * was written for [timeoutMillis].
     */
    suspend fun await(done: CompletableDeferred<Unit>, clock: SyncClock, timeoutMillis: Long) {
        while (true) {
            if (done.isCompleted) return done.await()
            val mark = written.value
            val timer = scope.async { clock.sleep(timeoutMillis) }
            val moved = scope.async { written.first { it != mark } }
            try {
                val finished = select<Boolean> {
                    done.onAwait { true }
                    moved.onAwait { false }
                    timer.onAwait { if (written.value == mark) throw SyncTransportException.TimedOut() else false }
                }
                if (finished) return
            } finally {
                timer.cancel()
                moved.cancel()
            }
        }
    }

    /** Waits for everything posted so far (or the timeout), then stops the writer. */
    suspend fun close(clock: SyncClock, timeoutMillis: Long, flush: Boolean) {
        if (flush && failure == null) {
            val done = CompletableDeferred<Unit>()
            queue.trySend(null to done)
            runCatching { await(done, clock, timeoutMillis) }
        }
        queue.close()
        writer.cancel()
    }
}
