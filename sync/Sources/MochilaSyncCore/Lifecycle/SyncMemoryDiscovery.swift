import Foundation

/// An in-process stand-in for a LAN: every `SyncMemoryDiscovery` attached to the same network sees the others'
/// advertisements. Used by engine tests, previews and the fake peers; it opens no sockets. Kotlin twin in
/// SyncMemoryDiscovery.kt.
public final class SyncMemoryDiscoveryNetwork: @unchecked Sendable {
    fileprivate struct Ad {
        var owner: ObjectIdentifier
        var service: SyncDiscoveredService
        var txt: [String: String]
    }

    private let lock = NSRecursiveLock()
    /// Events reach browsers on this serial queue, never on the caller's stack, like Bonjour's own callbacks. A
    /// lifecycle engine advertises while holding its lock and takes that lock again for each discovery event, so a
    /// synchronous delivery between two engines advertising at once deadlocked them (lock order A→B and B→A).
    private let delivery = DispatchQueue(label: "mochila.sync.memory-discovery")
    fileprivate var ads: [String: Ad] = [:]
    fileprivate var browsers: [ObjectIdentifier: (app: String, events: @Sendable (SyncDiscoveryEvent) -> Void)] = [:]
    public let host: String

    public init(host: String = "127.0.0.1") {
        self.host = host
    }

    /// The TXT records currently advertised, by alias (what a sniffer on the LAN would see).
    public var advertisedTXT: [String: [String: String]] { lock.withLock { ads.mapValues(\.txt) } }

    fileprivate func publish(_ ad: Ad) {
        let targets = lock.withLock { () -> [(@Sendable (SyncDiscoveryEvent) -> Void)] in
            ads[ad.service.alias] = ad
            return browsers.filter { $0.key != ad.owner && $0.value.app == ad.service.app }.map(\.value.events)
        }
        deliver { targets.forEach { $0(.found(ad.service)) } }
    }

    private func deliver(_ work: @escaping @Sendable () -> Void) { delivery.async(execute: work) }

    /// Waits until every event published so far has been delivered (tests).
    public func drain() { delivery.sync {} }

    fileprivate func withdraw(owner: ObjectIdentifier) {
        let (gone, targets) = lock.withLock { () -> ([Ad], [(String, @Sendable (SyncDiscoveryEvent) -> Void)]) in
            let gone = ads.values.filter { $0.owner == owner }
            gone.forEach { ads[$0.service.alias] = nil }
            return (gone, browsers.filter { $0.key != owner }.map { ($0.value.app, $0.value.events) })
        }
        deliver {
            for ad in gone {
                for (app, events) in targets where app == ad.service.app { events(.lost(alias: ad.service.alias)) }
            }
        }
    }

    fileprivate func subscribe(owner: ObjectIdentifier, app: String, events: @escaping @Sendable (SyncDiscoveryEvent) -> Void) {
        let existing = lock.withLock { () -> [SyncDiscoveredService] in
            browsers[owner] = (app, events)
            return ads.values.filter { $0.owner != owner && $0.service.app == app }.map(\.service)
                .sorted { $0.alias < $1.alias }
        }
        deliver { existing.forEach { events(.found($0)) } }
    }

    fileprivate func unsubscribe(owner: ObjectIdentifier) {
        lock.withLock { browsers[owner] = nil }
    }

    /// Simulates the OS denying local network access to every browser.
    public func denyPermission() {
        let targets = lock.withLock { browsers.values.map(\.events) }
        deliver { targets.forEach { $0(.failed(permissionDenied: true)) } }
    }
}

/// A `SyncDiscovery` on a `SyncMemoryDiscoveryNetwork`. Counts calls so tests can assert «zero sync traffic».
public final class SyncMemoryDiscovery: SyncDiscovery, @unchecked Sendable {
    public static let serviceType = "_mochila._tcp"

    public let network: SyncMemoryDiscoveryNetwork
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    public init(network: SyncMemoryDiscoveryNetwork) {
        self.network = network
    }

    public func count(_ call: String) -> Int { lock.withLock { counts[call] ?? 0 } }
    public var advertiseCalls: Int { count("advertise") }
    public var browseCalls: Int { count("browse") }
    public var isAdvertising: Bool { count("advertise") > count("stopAdvertising") }
    public var isBrowsing: Bool { count("browse") > count("stopBrowsing") }

    private func bump(_ call: String) { lock.withLock { counts[call, default: 0] += 1 } }

    public func advertise(alias: String, app: String, port: UInt16) throws {
        bump("advertise")
        let service = SyncDiscoveredService(alias: alias, v: 1, app: app,
                                            endpoint: SyncEndpoint(host: network.host, port: port))
        network.publish(.init(owner: ObjectIdentifier(self), service: service, txt: ["v": "1", "app": app]))
    }

    public func stopAdvertising() {
        bump("stopAdvertising")
        network.withdraw(owner: ObjectIdentifier(self))
    }

    public func browse(app: String, events: @escaping @Sendable (SyncDiscoveryEvent) -> Void) throws {
        bump("browse")
        network.subscribe(owner: ObjectIdentifier(self), app: app, events: events)
    }

    public func stopBrowsing() {
        bump("stopBrowsing")
        network.unsubscribe(owner: ObjectIdentifier(self))
    }
}
