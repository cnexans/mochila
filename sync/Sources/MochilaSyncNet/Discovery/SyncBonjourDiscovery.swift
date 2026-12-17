import dnssd
import Foundation
import MochilaSyncCore
import Network

/// Bonjour advertising and browsing of `_mochila._tcp` (RFC «Connection lifecycle» 1). Kotlin twin: NsdDiscovery in
/// sync-android.
///
/// - Advertising registers the rotating random alias for the listener's port with DNS-SD (`DNSServiceRegister`, the
///   same daemon NWListener uses; the listener itself belongs to the transport). TXT holds only `v` and `app`.
/// - Browsing uses NWBrowser with TXT records, keeps only services whose TXT names this app and protocol v1, and
///   resolves each to a host and port with `DNSServiceResolve`. The key is never discovered: TLS checks the pin.
/// - A local-network denial (`kDNSServiceErr_PolicyDenied`) reports `.failed(permissionDenied: true)`.
///
/// Only the lifecycle engine calls this, and only while the consent policy allows it. Apps declare
/// NSLocalNetworkUsageDescription and NSBonjourServices [_mochila._tcp].
public final class SyncBonjourDiscovery: SyncDiscovery, @unchecked Sendable {
    public static let serviceType = "_mochila._tcp"
    public static let domain = "local."

    private let queue = DispatchQueue(label: "dev.mochila.sync.bonjour")
    private let lock = NSLock()
    private var registration: DNSServiceRef?
    private var browser: NWBrowser?
    private var generation = 0
    private var resolving: [String: Resolution] = [:]
    private var txt: [String: [String: String]] = [:]

    public init() {}

    /// TXT records of the services seen by the current browse, by alias (tests check that only v and app appear).
    public var observedTXT: [String: [String: String]] { lock.withLock { txt } }

    /// The TXT record this device advertises: protocol major version and app, nothing else.
    public static func txtRecord(app: String) -> [String: String] { ["v": "1", "app": app] }

    // MARK: Advertise

    public func advertise(alias: String, app: String, port: UInt16) throws {
        stopAdvertising()
        var record = TXTRecordRef()
        TXTRecordCreate(&record, 0, nil)
        defer { TXTRecordDeallocate(&record) }
        for (key, value) in Self.txtRecord(app: app).sorted(by: { $0.key < $1.key }) {
            let bytes = Array(value.utf8)
            guard bytes.count < 256, TXTRecordSetValue(&record, key, UInt8(bytes.count), bytes) == kDNSServiceErr_NoError
            else { throw SyncTransportError.failed(reason: "txt") }
        }
        var ref: DNSServiceRef?
        let err = DNSServiceRegister(&ref, 0, 0, alias, Self.serviceType, nil, nil, port.bigEndian,
                                     TXTRecordGetLength(&record), TXTRecordGetBytesPtr(&record),
                                     { _, _, _, _, _, _, _ in }, nil)
        guard err == kDNSServiceErr_NoError, let ref else {
            throw SyncTransportError.failed(reason: err == kDNSServiceErr_PolicyDenied ? "permission" : "register")
        }
        DNSServiceSetDispatchQueue(ref, queue)
        lock.withLock { registration = ref }
    }

    public func stopAdvertising() {
        guard let ref = lock.withLock({ () -> DNSServiceRef? in
            defer { registration = nil }
            return registration
        }) else { return }
        queue.async { DNSServiceRefDeallocate(ref) }
    }

    // MARK: Browse

    public func browse(app: String, events: @escaping @Sendable (SyncDiscoveryEvent) -> Void) throws {
        stopBrowsing()
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: Self.domain), using: parameters)
        let current: Int = lock.withLock {
            generation += 1
            self.browser = browser
            return generation
        }
        let emit: @Sendable (SyncDiscoveryEvent) -> Void = { [weak self] event in
            guard let self, self.lock.withLock({ self.generation == current }) else { return }
            events(event)
        }
        browser.stateUpdateHandler = { state in
            switch state {
            case .failed(let error):
                emit(.failed(permissionDenied: Self.isPolicyDenied(error)))
            case .waiting(let error) where Self.isPolicyDenied(error):
                emit(.failed(permissionDenied: true))
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            guard let self else { return }
            for change in changes {
                switch change {
                case .added(let result):
                    self.found(result, app: app, generation: current, emit: emit)
                case .changed(old: _, new: let result, flags: _):
                    self.found(result, app: app, generation: current, emit: emit)
                case .removed(let result):
                    if case .service(let name, _, _, _) = result.endpoint {
                        self.lock.withLock { self.txt[name] = nil }
                        emit(.lost(alias: name))
                    }
                default:
                    break
                }
            }
        }
        browser.start(queue: queue)
    }

    public func stopBrowsing() {
        let (browser, resolving) = lock.withLock { () -> (NWBrowser?, [Resolution]) in
            generation += 1
            defer {
                self.browser = nil
                self.resolving.removeAll()
                txt.removeAll()
            }
            return (self.browser, Array(self.resolving.values))
        }
        browser?.cancel()
        if !resolving.isEmpty { queue.async { resolving.forEach { $0.ref.map(DNSServiceRefDeallocate) } } }
    }

    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == kDNSServiceErr_PolicyDenied }
        return false
    }

    /// Runs on `queue`.
    private func found(_ result: NWBrowser.Result, app: String, generation current: Int,
                       emit: @escaping @Sendable (SyncDiscoveryEvent) -> Void) {
        guard case .service(let name, let type, let domain, let interface) = result.endpoint,
              case .bonjour(let record) = result.metadata else { return }
        let fields = record.dictionary
        guard fields["app"] == app, let v = fields["v"].flatMap(Int.init), v == 1 else { return }
        lock.withLock { txt[name] = fields }
        resolve(name: name, type: type, domain: domain, interface: UInt32(clamping: interface?.index ?? 0), generation: current) { host, port in
            emit(.found(SyncDiscoveredService(alias: name, v: v, app: app, endpoint: SyncEndpoint(host: host, port: port))))
        }
    }

    private final class Resolution {
        let done: (String, UInt16) -> Void
        var ref: DNSServiceRef?
        init(_ done: @escaping (String, UInt16) -> Void) { self.done = done }
    }

    /// Runs on `queue`. Resolves the service once to its host target and port. The `Resolution` stays alive in
    /// `resolving` (or in the deallocating block) for as long as its ref can call back.
    private func resolve(name: String, type: String, domain: String, interface: UInt32, generation current: Int,
                         done: @escaping (String, UInt16) -> Void) {
        let key = "\(name).\(type)\(domain)"
        let busy = lock.withLock { generation != current || resolving[key] != nil }
        guard !busy else { return }
        let resolution = Resolution { [weak self] host, port in
            guard let self else { return }
            let finished: Resolution? = self.lock.withLock { self.resolving.removeValue(forKey: key) }
            if let ref = finished?.ref { DNSServiceRefDeallocate(ref) }  // on `queue`, inside its own callback
            if finished != nil { done(host, port) }
        }
        var ref: DNSServiceRef?
        let err = DNSServiceResolve(&ref, 0, interface, name, type, domain, { _, _, _, error, _, host, port, _, _, context in
            guard error == kDNSServiceErr_NoError, let host, let context else { return }
            let resolution = Unmanaged<Resolution>.fromOpaque(context).takeUnretainedValue()
            var target = String(cString: host)
            if target.hasSuffix(".") { target.removeLast() }
            resolution.done(target, UInt16(bigEndian: port))
        }, Unmanaged.passUnretained(resolution).toOpaque())
        guard err == kDNSServiceErr_NoError, let ref else { return }
        resolution.ref = ref
        lock.withLock { resolving[key] = resolution }
        DNSServiceSetDispatchQueue(ref, queue)
    }
}
