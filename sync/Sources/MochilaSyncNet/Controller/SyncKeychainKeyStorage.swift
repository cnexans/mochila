import Foundation
import Security

/// The apps' per-app identity in the Keychain (RFC «Connection lifecycle» 2): a generic password item holding the
/// 97-byte key material of `SyncKeyStorageIdentityProvider`, this device only, never synchronized (iCloud Keychain
/// would copy the key to other devices), readable after the first unlock so a round can finish when the screen locks.
///
/// macOS tries the data-protection keychain first; unsigned Debug builds lack the entitlement it needs
/// (errSecMissingEntitlement), so they, and only they, fall back to the login keychain. A data-protection lookup that
/// finds nothing (errSecItemNotFound) never falls back.
public final class SyncKeychainKeyStorage: SyncKeyStorage, @unchecked Sendable {
    public static let defaultService = "dev.mochila.sync.identity"
    public let service: String

    public init(service: String = SyncKeychainKeyStorage.defaultService) {
        self.service = service
    }

    private func query(_ app: String, dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: app,
            kSecAttrSynchronizable as String: false,
        ]
        #if os(macOS)
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return q
    }

    private var modes: [Bool] {
        #if os(macOS)
        [true, false]
        #else
        [true]
        #endif
    }

    public func load(app: String) throws -> Data? {
        for dp in modes {
            var q = query(app, dataProtection: dp)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            switch status {
            case errSecSuccess: return out as? Data
            case errSecItemNotFound, errSecMissingEntitlement:
                // Security round 1: an entitled build that finds nothing never adopts a login-keychain item another
                // local process could have planted (with a permissive ACL, ignoring ThisDeviceOnly).
                if dp && !Self.fallsBackToLoginKeychain(after: status) { return nil }
                continue
            default: throw SyncKeychainError(status: status)
            }
        }
        return nil
    }

    /// Only a build without the data-protection keychain entitlement (unsigned Debug) uses the login keychain.
    static func fallsBackToLoginKeychain(after status: OSStatus) -> Bool { status == errSecMissingEntitlement }

    public func store(_ material: Data, app: String) throws {
        var last = errSecSuccess
        for dp in modes {
            SecItemDelete(query(app, dataProtection: dp) as CFDictionary)
            var q = query(app, dataProtection: dp)
            q[kSecValueData as String] = material
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            last = SecItemAdd(q as CFDictionary, nil)
            if last == errSecSuccess { return }
            if last != errSecMissingEntitlement { break }
        }
        throw SyncKeychainError(status: last)
    }

    public func delete(app: String) throws {
        for dp in modes {
            let status = SecItemDelete(query(app, dataProtection: dp) as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else {
                throw SyncKeychainError(status: status)
            }
        }
    }
}

/// A Keychain call failed with this OSStatus.
public struct SyncKeychainError: Error, Equatable, Sendable {
    public let status: OSStatus
}

/// Local interface addresses for the QR endpoint. Reads the interface table only; sends nothing.
public enum SyncLocalAddress {
    /// IPv4 addresses of up, non-loopback interfaces, Wi-Fi/Ethernet (`en*`) first, then hotspot bridges.
    public static func ipv4() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [(name: String, address: String)] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(p.pointee.ifa_flags)
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            found.append((String(cString: p.pointee.ifa_name), String(cString: host)))
        }
        func rank(_ name: String) -> Int { name.hasPrefix("en") ? 0 : name.hasPrefix("bridge") ? 1 : 2 }
        return found.sorted { (rank($0.name), $0.name) < (rank($1.name), $1.name) }.map(\.address)
    }
}
