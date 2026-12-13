import Foundation
import CryptoKit

/// SHA-256 helpers (lowercase hex everywhere).
public enum Hashing {
    public static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    public static func sha256(_ text: String) -> String { sha256(Data(text.utf8)) }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        let table = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for b in digest { out.append(table[Int(b >> 4)]); out.append(table[Int(b & 0x0F)]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Streams a file through SHA-256 in 1 MiB reads (never loads it whole). `isCancelled` is checked between reads
    /// (a cancelled hash throws `conflict` «Cancelado»).
    public static func sha256(fileAt url: URL, isCancelled: () -> Bool = { false }) throws -> String {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw LibretaErrorFactory.io("No se puede leer \(url.lastPathComponent)", error)
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if isCancelled() { throw LibretaErrorFactory.cancelled }
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch {
                throw LibretaErrorFactory.io("No se puede leer \(url.lastPathComponent)", error)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }
}
