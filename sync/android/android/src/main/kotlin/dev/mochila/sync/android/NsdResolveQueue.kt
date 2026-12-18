package dev.mochila.sync.android

/**
 * Which `_mochila._tcp` services NsdDiscovery resolves, and when (review round 3). NsdManager caps the requests of one
 * client (10 in AOSP, shared with discovery and registration), so resolution is one-shot, at most [maxActive] at a
 * time, and a failed registration is retried up to [maxAttempts] times. A service whose TXT names another app is
 * ignored until it is lost, so a LAN with many services never starves the resolution of a newly opened device.
 * Not thread-safe: the caller holds its own lock.
 */
class NsdResolveQueue<T>(private val maxActive: Int = MAX_ACTIVE, private val maxAttempts: Int = MAX_ATTEMPTS) {
    private val active = LinkedHashSet<String>()
    private val waiting = LinkedHashMap<String, T>()
    private val attempts = HashMap<String, Int>()
    private val ignored = HashSet<String>()

    val activeCount: Int get() = active.size

    /** A found service; returns the services to start resolving now. */
    fun found(alias: String, item: T): List<Pair<String, T>> {
        if (alias in active || alias in waiting || alias in ignored) return emptyList()
        waiting[alias] = item
        return next()
    }

    /** One resolution answered; [otherApp] when its TXT names another app (ignored until lost). */
    fun resolved(alias: String, otherApp: Boolean): List<Pair<String, T>> {
        active.remove(alias)
        attempts.remove(alias)
        if (otherApp) ignored.add(alias)
        return next()
    }

    /** A registration that failed (for example over the per-client cap): retried later, a bounded number of times. */
    fun failed(alias: String, item: T): List<Pair<String, T>> {
        active.remove(alias)
        val n = (attempts[alias] ?: 0) + 1
        attempts[alias] = n
        if (n < maxAttempts) waiting[alias] = item else attempts.remove(alias)
        return next()
    }

    /** A lost service; returns whether it was being resolved (its callback must be unregistered) and what starts next. */
    fun lost(alias: String): Pair<Boolean, List<Pair<String, T>>> {
        val wasActive = active.remove(alias)
        waiting.remove(alias)
        attempts.remove(alias)
        ignored.remove(alias)
        return wasActive to next()
    }

    fun clear() {
        active.clear()
        waiting.clear()
        attempts.clear()
        ignored.clear()
    }

    private fun next(): List<Pair<String, T>> {
        val out = ArrayList<Pair<String, T>>()
        while (active.size < maxActive) {
            val alias = waiting.keys.firstOrNull() ?: break
            val item = waiting.remove(alias)!!
            active.add(alias)
            out += alias to item
        }
        return out
    }

    companion object {
        const val MAX_ACTIVE = 3
        const val MAX_ATTEMPTS = 3
    }
}
