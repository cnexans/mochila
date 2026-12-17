package dev.mochila.sync.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import dev.mochila.sync.SyncDiscoveredService
import dev.mochila.sync.SyncDiscovery
import dev.mochila.sync.SyncDiscoveryEvent
import dev.mochila.sync.SyncEndpoint
import java.net.Inet4Address
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * DNS-SD advertise, discover and resolve of `_mochila._tcp` with NsdManager (Swift twin: SyncBonjourDiscovery). TXT holds
 * only `v` and `app`; the instance name is the rotating alias chosen by the lifecycle engine. Only the engine calls it,
 * and only while the consent policy allows. Resolution uses [NsdManager.registerServiceInfoCallback] (API 34).
 */
class NsdDiscovery(context: Context, private val executor: Executor = Executors.newSingleThreadExecutor()) : SyncDiscovery {
    private val nsd: NsdManager = context.getSystemService(NsdManager::class.java)
    private val lock = Any()
    private var registration: NsdManager.RegistrationListener? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private val resolving = HashMap<String, NsdManager.ServiceInfoCallback>()
    private var generation = 0

    override fun advertise(alias: String, app: String, port: Int) {
        stopAdvertising()
        val info = NsdServiceInfo().apply {
            serviceName = alias
            serviceType = SyncDiscovery.SERVICE_TYPE
            this.port = port
            for ((k, v) in txtRecord(app)) setAttribute(k, v)
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {}
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {}
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
        }
        synchronized(lock) { registration = listener }
        nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    override fun stopAdvertising() {
        val listener = synchronized(lock) { registration.also { registration = null } } ?: return
        runCatching { nsd.unregisterService(listener) }
    }

    override fun browse(app: String, events: (SyncDiscoveryEvent) -> Unit) {
        stopBrowsing()
        val current = synchronized(lock) { ++generation }
        val emit = { e: SyncDiscoveryEvent -> if (synchronized(lock) { generation == current }) events(e) }
        val listener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = emit(SyncDiscoveryEvent.Failed(permissionDenied = false))
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) = resolve(serviceInfo, app, current, emit)
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                val cb = synchronized(lock) { resolving.remove(serviceInfo.serviceName) }
                cb?.let { runCatching { nsd.unregisterServiceInfoCallback(it) } }
                emit(SyncDiscoveryEvent.Lost(serviceInfo.serviceName))
            }
        }
        synchronized(lock) { discovery = listener }
        nsd.discoverServices(SyncDiscovery.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    override fun stopBrowsing() {
        val (listener, callbacks) = synchronized(lock) {
            generation += 1
            val l = discovery
            discovery = null
            val c = resolving.values.toList()
            resolving.clear()
            l to c
        }
        callbacks.forEach { runCatching { nsd.unregisterServiceInfoCallback(it) } }
        listener?.let { runCatching { nsd.stopServiceDiscovery(it) } }
    }

    private fun resolve(found: NsdServiceInfo, app: String, current: Int, emit: (SyncDiscoveryEvent) -> Unit) {
        val alias = found.serviceName
        val callback = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                synchronized(lock) { resolving.remove(alias) }
            }

            override fun onServiceUpdated(serviceInfo: NsdServiceInfo) {
                val addresses = serviceInfo.hostAddresses
                val host = (addresses.firstOrNull { it is Inet4Address } ?: addresses.firstOrNull())?.hostAddress ?: return
                val service = serviceFrom(alias, serviceInfo.attributes, host, serviceInfo.port, app) ?: return
                emit(SyncDiscoveryEvent.Found(service))
            }

            override fun onServiceLost() {}
            override fun onServiceInfoCallbackUnregistered() {}
        }
        val fresh = synchronized(lock) {
            if (generation != current || alias in resolving) false else {
                resolving[alias] = callback
                true
            }
        }
        if (fresh) runCatching { nsd.registerServiceInfoCallback(found, executor, callback) }
    }

    companion object {
        /** The TXT record this device advertises: protocol major version and app, nothing else. */
        fun txtRecord(app: String) = mapOf("v" to "1", "app" to app)

        /** A discovered service for [app] protocol v1, or null when the TXT names another app or version. */
        fun serviceFrom(alias: String, attributes: Map<String, ByteArray?>, host: String, port: Int, app: String): SyncDiscoveredService? {
            val txt = attributes.mapValues { it.value?.toString(Charsets.UTF_8) }
            if (txt["app"] != app || txt["v"] != "1" || port !in 1..65535) return null
            return SyncDiscoveredService(alias, 1, app, SyncEndpoint(host, port))
        }
    }
}
