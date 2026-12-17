package dev.mochila.sync

/**
 * An in-process stand-in for a LAN (engine tests, previews, the fake peers); opens no sockets. Swift twin:
 * SyncMemoryDiscovery.swift.
 */
class SyncMemoryDiscoveryNetwork(val host: String = "127.0.0.1") {
    internal class Ad(val owner: Any, val service: SyncDiscoveredService, val txt: Map<String, String>)

    private val ads = LinkedHashMap<String, Ad>()

    /**
     * Found/Lost for other browsers arrive on one serial thread, as a real LAN's callbacks do: delivering them on the
     * advertiser's thread let two lifecycle engines, each advertising under its own lock, deadlock on each other.
     */
    private val delivery = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "mochila-memory-lan").apply { isDaemon = true }
    }
    private val browsers = LinkedHashMap<Any, Pair<String, (SyncDiscoveryEvent) -> Unit>>()

    /** TXT records currently advertised, by alias (what a sniffer on the LAN would see). */
    val advertisedTxt: Map<String, Map<String, String>> @Synchronized get() = ads.mapValues { it.value.txt }

    internal fun publish(ad: Ad) {
        val targets = synchronized(this) {
            ads[ad.service.alias] = ad
            browsers.filter { it.key !== ad.owner && it.value.first == ad.service.app }.map { it.value.second }
        }
        delivery.execute { targets.forEach { it(SyncDiscoveryEvent.Found(ad.service)) } }
    }

    internal fun withdraw(owner: Any) {
        val (gone, targets) = synchronized(this) {
            val gone = ads.values.filter { it.owner === owner }
            gone.forEach { ads.remove(it.service.alias) }
            gone to browsers.filter { it.key !== owner }.map { it.value }
        }
        delivery.execute {
            for (ad in gone) for ((app, events) in targets) if (app == ad.service.app) events(SyncDiscoveryEvent.Lost(ad.service.alias))
        }
    }

    internal fun subscribe(owner: Any, app: String, events: (SyncDiscoveryEvent) -> Unit) {
        val existing = synchronized(this) {
            browsers[owner] = app to events
            ads.values.filter { it.owner !== owner && it.service.app == app }.map { it.service }.sortedBy { it.alias }
        }
        existing.forEach { events(SyncDiscoveryEvent.Found(it)) }
    }

    @Synchronized
    internal fun unsubscribe(owner: Any) {
        browsers.remove(owner)
    }

    /** Simulates the OS denying local network access to every browser. */
    fun denyPermission() {
        val targets = synchronized(this) { browsers.values.map { it.second } }
        targets.forEach { it(SyncDiscoveryEvent.Failed(permissionDenied = true)) }
    }
}

/** A [SyncDiscovery] on a [SyncMemoryDiscoveryNetwork] that counts calls («zero sync traffic» tests). */
class SyncMemoryDiscovery(val network: SyncMemoryDiscoveryNetwork) : SyncDiscovery {
    private val counts = HashMap<String, Int>()

    @Synchronized
    fun count(call: String) = counts[call] ?: 0
    val isAdvertising get() = count("advertise") > count("stopAdvertising")
    val isBrowsing get() = count("browse") > count("stopBrowsing")

    @Synchronized
    private fun bump(call: String) {
        counts[call] = (counts[call] ?: 0) + 1
    }

    override fun advertise(alias: String, app: String, port: Int) {
        bump("advertise")
        val service = SyncDiscoveredService(alias, 1, app, SyncEndpoint(network.host, port))
        network.publish(SyncMemoryDiscoveryNetwork.Ad(this, service, mapOf("v" to "1", "app" to app)))
    }

    override fun stopAdvertising() {
        bump("stopAdvertising")
        network.withdraw(this)
    }

    override fun browse(app: String, events: (SyncDiscoveryEvent) -> Unit) {
        bump("browse")
        network.subscribe(this, app, events)
    }

    override fun stopBrowsing() {
        bump("stopBrowsing")
        network.unsubscribe(this)
    }
}
