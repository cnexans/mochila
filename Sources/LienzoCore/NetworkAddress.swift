import Foundation

/// Private-network detection for link previews (the SSRF guard of `LinkPreviewer` and `URLSessionTransport`).
///
/// A link the user pastes may point anywhere, but what a page makes the previewer fetch (redirects, meta refresh,
/// og:image, icons) must not reach the user's own machine or LAN unless the user's URL itself is there.
/// Pinned by `conformance/pure/link_previews.json` (`url.isPrivateHost`); the Kotlin port (`NetworkAddress`) is
/// identical.
public enum NetworkAddress {
    /// Host names that never leave the local network (after lowercasing and dropping one trailing dot).
    public static let privateSuffixes = [".localhost", ".local", ".internal", ".lan", ".home.arpa"]

    /// True when `host` names the local machine or a private / link-local / reserved network: `localhost` and
    /// `privateSuffixes`, a host without any dot (`nas`, `router`: resolved through the LAN's search domains), and
    /// IP literals in `isPrivate(address:)`. IPv4 literals are read like `inet_aton` (`127.1`, `2130706433`,
    /// `0x7f.0.0.1`, `0177.0.0.1`), since the system resolver accepts those forms too; IPv6 literals may be
    /// bracketed and carry a zone (`[fe80::1%en0]`).
    public static func isPrivateHost(_ raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        if host.hasSuffix(".") { host = String(host.dropLast()) }
        if host.isEmpty { return true }
        if let v4 = parseIPv4(host) { return isPrivate(address: v4) }
        if host.contains(":") { return parseIPv6(host).map(isPrivate(address:)) ?? true }
        if host == "localhost" || privateSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        return !host.contains(".")
    }

    /// Host of an absolute URL is private (`isPrivateHost`); false when the URL has no host.
    public static func isPrivateURL(_ url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host, !host.isEmpty else { return false }
        return isPrivateHost(host)
    }

    /// Bytes of an IPv4 (4) or IPv6 (16) address are private: IPv4 `0/8`, `10/8`, `100.64/10`, `127/8`,
    /// `169.254/16`, `172.16/12`, `192.0.0/24`, `192.168/16`, `198.18/15`, `224/4` and above; IPv6 `::`, `::1`,
    /// `fc00::/7`, `fe80::/10`, `fec0::/10`, `ff00::/8`, and IPv4 embedded in `::ffff:0:0/96`, `::/96` or
    /// `64:ff9b::/96` (checked as IPv4). Any other length counts as private.
    public static func isPrivate(address b: [UInt8]) -> Bool {
        if b.count == 4 {
            let a = b[0], c = b[1]
            return a == 0 || a == 10 || a == 127 || (a == 100 && (64...127).contains(c)) || (a == 169 && c == 254)
                || (a == 172 && (16...31).contains(c)) || (a == 192 && c == 168) || (a == 192 && c == 0 && b[2] == 0)
                || (a == 198 && (c == 18 || c == 19)) || a >= 224
        }
        guard b.count == 16 else { return true }
        if b.allSatisfy({ $0 == 0 }) { return true }
        if b[0] & 0xFE == 0xFC { return true }
        if b[0] == 0xFE && (b[1] & 0xC0 == 0x80 || b[1] & 0xC0 == 0xC0) { return true }
        if b[0] == 0xFF { return true }
        let v4 = Array(b[12...])
        if b[0..<10].allSatisfy({ $0 == 0 }) && ((b[10] == 0xFF && b[11] == 0xFF) || (b[10] == 0 && b[11] == 0)) {
            return isPrivate(address: v4)
        }
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && b[4..<12].allSatisfy({ $0 == 0 }) {
            return isPrivate(address: v4)
        }
        return false
    }

    /// `inet_aton` forms: 1–4 dot-separated parts, each decimal, octal (leading `0`) or hex (`0x`); the last part
    /// fills the remaining bytes. Nil when the text is not such a number.
    public static func parseIPv4(_ s: String) -> [UInt8]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt64] = []
        for p in parts {
            var digits = Substring(p)
            var radix = 10
            if digits.hasPrefix("0x") || digits.hasPrefix("0X") {
                radix = 16; digits = digits.dropFirst(2)
            } else if digits.count > 1 && digits.hasPrefix("0") {
                radix = 8; digits = digits.dropFirst()
            }
            guard !digits.isEmpty, digits.count <= 12, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  let v = UInt64(digits, radix: radix) else { return nil }
            values.append(v)
        }
        for v in values.dropLast() where v > 255 { return nil }
        let lastBytes = 4 - (values.count - 1)
        guard values.last! < (UInt64(1) << UInt64(8 * lastBytes)) else { return nil }
        var out = values.dropLast().map { UInt8($0) }
        let last = values.last!
        for i in stride(from: lastBytes - 1, through: 0, by: -1) { out.append(UInt8((last >> UInt64(8 * i)) & 0xFF)) }
        return out
    }

    /// An IPv6 literal (`::` compression, trailing dotted IPv4) as 16 bytes; nil when malformed.
    public static func parseIPv6(_ s: String) -> [UInt8]? {
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") }) else { return nil }
        let halves = s.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func groups(_ text: String) -> [UInt16]? {
            if text.isEmpty { return [] }
            var out: [UInt16] = []
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            for (i, p) in parts.enumerated() {
                if p.contains(".") {
                    // Dotted IPv4 only as the last part, in plain decimal.
                    guard i == parts.count - 1 else { return nil }
                    let octets = p.split(separator: ".", omittingEmptySubsequences: false)
                    guard octets.count == 4 else { return nil }
                    var bytes: [UInt8] = []
                    for o in octets {
                        guard !o.isEmpty, o.count <= 3, o.allSatisfy({ $0.isASCII && $0.isNumber }), let v = UInt16(o), v <= 255 else { return nil }
                        bytes.append(UInt8(v))
                    }
                    out.append(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
                    out.append(UInt16(bytes[2]) << 8 | UInt16(bytes[3]))
                } else {
                    guard !p.isEmpty, p.count <= 4, let v = UInt16(p, radix: 16) else { return nil }
                    out.append(v)
                }
            }
            return out
        }
        guard let head = groups(halves[0]) else { return nil }
        var all: [UInt16]
        if halves.count == 2 {
            guard let tail = groups(halves[1]), head.count + tail.count <= 7 else { return nil }
            all = head + Array(repeating: 0, count: 8 - head.count - tail.count) + tail
        } else {
            guard head.count == 8 else { return nil }
            all = head
        }
        return all.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }
}
