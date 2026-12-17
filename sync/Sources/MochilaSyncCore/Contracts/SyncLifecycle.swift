import Foundation

/// A `_mochila._tcp` service seen on the LAN. TXT holds only `v` and `app`; the instance name is a rotating random alias.
/// Discovery never reveals the key: the pin is checked by TLS on connect.
public struct SyncDiscoveredService: Hashable, Sendable {
    public var alias: String
    public var v: Int
    public var app: String
    public var endpoint: SyncEndpoint

    public init(alias: String, v: Int, app: String, endpoint: SyncEndpoint) {
        self.alias = alias
        self.v = v
        self.app = app
        self.endpoint = endpoint
    }
}

public enum SyncDiscoveryEvent: Equatable, Sendable {
    case found(SyncDiscoveredService)
    case lost(alias: String)
    /// Browsing failed or local network permission is missing. `permissionDenied` drives a separate explanation.
    case failed(permissionDenied: Bool)
}

/// DNS-SD advertise and browse (owner: T4; Bonjour on Apple, NsdManager on Android). Only called while the lifecycle
/// policy allows it.
public protocol SyncDiscovery: AnyObject {
    static var serviceType: String { get }
    func advertise(alias: String, app: String, port: UInt16) throws
    func stopAdvertising()
    func browse(app: String, events: @escaping @Sendable (SyncDiscoveryEvent) -> Void) throws
    func stopBrowsing()
}

/// Inputs to the consent and lifecycle policy (RFC «Consent and lifecycle»).
public struct SyncLifecycleState: Equatable, Sendable {
    /// The user enabled sync for this app (default off).
    public var consent: Bool
    public var paused: Bool
    public var foreground: Bool
    /// The OS local-network permission; nil while unknown (never prompted).
    public var networkPermission: Bool?
    /// A pairing window is open.
    public var pairing: Bool
    /// A manual «Sincronizar ahora» encounter is running (allowed once while paused, in the foreground).
    public var manualEncounter: Bool

    public init(consent: Bool = false, paused: Bool = false, foreground: Bool = false, networkPermission: Bool? = nil,
                pairing: Bool = false, manualEncounter: Bool = false) {
        self.consent = consent
        self.paused = paused
        self.foreground = foreground
        self.networkPermission = networkPermission
        self.pairing = pairing
        self.manualEncounter = manualEncounter
    }
}

/// What the device may do right now. All four stop together on pause, permission loss or background entry.
public struct SyncActivity: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let browse = SyncActivity(rawValue: 1)
    public static let advertise = SyncActivity(rawValue: 2)
    public static let listen = SyncActivity(rawValue: 4)
    public static let exchange = SyncActivity(rawValue: 8)
    public static let all: SyncActivity = [.browse, .advertise, .listen, .exchange]
}

/// The pure consent policy. The lifecycle controller applies its result; tests pin it in both languages.
public enum SyncLifecyclePolicy {
    public static func allowed(_ s: SyncLifecycleState) -> SyncActivity {
        guard s.consent, s.foreground, s.networkPermission != false else { return [] }
        if !s.paused { return .all }
        // Paused: one manual foreground encounter with a known device; no advertising. A pairing window only lets the
        // new device and this one find each other (advertise, browse, and listen for untrusted keys: code pairing has
        // the lower pin dial a discovered service); it never lifts the pause for exchange with trusted peers.
        var a: SyncActivity = s.manualEncounter ? [.browse, .listen, .exchange] : []
        if s.pairing { a.formUnion([.browse, .advertise, .listen]) }
        return a
    }
}

/// Host events that drive rounds and the policy (RFC «Connection lifecycle» 5).
public enum SyncLifecycleEvent: Equatable, Sendable {
    case foreground
    case background
    case networkPermission(granted: Bool)
    case networkChanged(available: Bool)
    /// A durable write settled; the controller debounces before starting a round.
    case durableWrite
    case manualSync(peer: SHA256Hex?)
}

/// Owns discovery, the listener and round scheduling for one app (owner: T2 engine side, wired by T7/T8 in the apps).
/// Rounds are serialized per pair; simultaneous connections keep the one initiated by the lower pin; retries back off
/// exponentially with jitter; manual sync bypasses the delay.
public protocol SyncLifecycleController: AnyObject {
    var state: SyncLifecycleState { get }
    var activity: SyncActivity { get }
    func handle(_ event: SyncLifecycleEvent)
    func setConsent(_ granted: Bool) throws
    func setPaused(_ paused: Bool) throws
}
