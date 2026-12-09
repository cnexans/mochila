import Foundation
import LibretaCore
import XCTest

/// `.libreta` files with large assets are streamed both ways: peak memory does not grow with the asset size.
final class LargeArchiveCLITests: CLITestCase {
    /// A one-page PDF carrying an uncompressed `bytes`-byte image (never drawn: text extraction and page counting
    /// stay cheap, the bytes just travel).
    static func bigPDF(bytes: Int) -> Data {
        var out = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        func obj(_ body: Data) {
            offsets.append(out.count)
            out.append(Data("\(offsets.count) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        obj(Data("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        obj(Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8))
        obj(Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /XObject << /Im1 5 0 R >> >> /Contents 4 0 R >>".utf8))
        obj(Data("<< /Length 3 >>\nstream\nq Q\nendstream".utf8))
        var image = Data("<< /Type /XObject /Subtype /Image /Width \(bytes / 1000) /Height 1000 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length \(bytes) >>\nstream\n".utf8)
        image.append(Data(repeating: 0x5A, count: bytes))
        image.append(Data("\nendstream".utf8))
        obj(image)
        let xref = out.count
        out.append(Data("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n".utf8))
        for o in offsets { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
        out.append(Data("trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return out
    }

    /// Runs the CLI under `/usr/bin/time -l` and returns its result and peak resident memory in bytes.
    func measured(_ args: [String], home: URL) throws -> (CLIResult, Int) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/time")
        p.arguments = ["-l", LibretaBinary.url!.path] + args + ["--json"]
        var env = ProcessInfo.processInfo.environment
        env["LIBRETA_HOME"] = home.path
        p.environment = env
        p.currentDirectoryURL = scratch
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        var errData = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        p.waitUntilExit()
        let stderr = String(decoding: errData, as: UTF8.self)
        let rss = stderr.split(separator: "\n").first { $0.contains("maximum resident set size") }
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") } ?? -1
        return (CLIResult(status: p.terminationStatus, stdout: outData, stderr: stderr, args: args), rss)
    }

    func test_largeAssetRoundTripHasBoundedMemory() throws {
        let assetBytes = 60_000_000
        let pdf = scratch.appendingPathComponent("grande.pdf")
        try Self.bigPDF(bytes: assetBytes).write(to: pdf)
        let id = ok("import", pdf.path)["notebook"]?["id"]?.stringValue ?? ""
        XCTAssertFalse(id.isEmpty)

        let archive = scratch.appendingPathComponent("grande.libreta")
        let (exported, exportRSS) = try measured(["export", id, "-o", archive.path], home: home)
        XCTAssertEqual(exported.status, 0, exported.stderr)
        let size = (try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, assetBytes * 4 / 3)

        let other = home.deletingLastPathComponent().appendingPathComponent("other")
        let (imported, importRSS) = try measured(["import", archive.path], home: other)
        XCTAssertEqual(imported.status, 0, imported.stderr)
        XCTAssertEqual(imported.json["assetCount"]?.intValue, 2, "the PDF and its cover thumbnail")
        XCTAssertEqual(imported.json["pageCount"]?.intValue, 1)
        // Before streaming, import peaked at ~4.5× the file (≈ 360 MB here) and export at ~2×.
        print("[perf] .libreta with a \(assetBytes / 1_000_000) MB asset: export peak RSS \(exportRSS / 1_048_576) MB, import \(importRSS / 1_048_576) MB")
        let limit = 64 * 1024 * 1024
        XCTAssertGreaterThan(exportRSS, 0)
        XCTAssertLessThan(exportRSS, limit, "export peak RSS \(exportRSS / 1_048_576) MB")
        XCTAssertLessThan(importRSS, limit, "import peak RSS \(importRSS / 1_048_576) MB")

        // The imported notebook exports to the same bytes but for the notebook's new id and timestamps.
        let back = scratch.appendingPathComponent("vuelta.libreta")
        let newId = imported.json["notebook"]?["id"]?.stringValue ?? ""
        let r = run(["export", newId, "-o", back.path], env: ["LIBRETA_HOME": other.path])
        XCTAssertEqual(r.status, 0, r.stderr)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: back.path)[.size] as? Int) ?? 0, size)
    }
}
