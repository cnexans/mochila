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

    /// Writes a `.libreta` with `pages` pages of `perPage` copies of `element` (a stroke from a real export), streamed
    /// to disk: about 550 bytes per stroke.
    static func strokeArchive(to url: URL, notebook: JSONValue, element: JSONValue, pages: Int, perPage: Int) throws {
        let digits = SortKey.digits
        func key(_ i: Int) -> String { "b" + String(digits[i / 62]) + String(digits[i % 62]) }
        precondition(perPage <= 62 * 62 && pages <= 62 * 62)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        var buf = Data()
        func put(_ s: String) throws {
            buf.append(Data(s.utf8))
            if buf.count > 1 << 20 { try h.write(contentsOf: buf); buf.removeAll(keepingCapacity: true) }
        }
        guard var template = element.objectValue, let paper = notebook["defaultPaper"] else { throw CocoaError(.coderInvalidValue) }
        try put("{\"assets\":[],\"elements\":[")
        for p in 0..<pages {
            for e in 0..<perPage {
                template["id"] = .string("e\(p)-\(e)")
                template["pageId"] = .string("p\(p)")
                template["zKey"] = .string(key(e))
                try put((p == 0 && e == 0 ? "" : ",") + CanonicalJSON.string(.object(template)))
            }
        }
        try put("],\"format\":\"libreta\",\"notebook\":" + CanonicalJSON.string(notebook) + ",\"pages\":[")
        for p in 0..<pages {
            let page: JSONValue = .object(["background": .null, "bookmarked": .bool(false), "createdAt": .int(1), "id": .string("p\(p)"),
                                           "paper": paper, "sortKey": .string(key(p)), "updatedAt": .int(1)])
            try put((p == 0 ? "" : ",") + CanonicalJSON.string(page))
        }
        try put("],\"version\":1}")
        try h.write(contentsOf: buf)
    }

    /// Review round 4: a `.libreta` with 200 000 strokes (≈ 110 MB) imports and exports in bounded memory: the
    /// elements are spooled to disk while reading and inserted one at a time (before, import held every element twice
    /// and peaked at ≈ 540 MB).
    func test_strokeHeavyArchiveHasBoundedMemory() throws {
        ok("new", "notebook", "Plantilla")
        ok("new", "stroke", "Plantilla", "--random", "1", "--seed", "3")
        let small = scratch.appendingPathComponent("plantilla.libreta")
        ok("export", "Plantilla", "-o", small.path)
        let doc = try JSONParser.parse(Data(contentsOf: small))
        guard let notebook = doc["notebook"], let element = doc["elements"]?.arrayValue?.first else {
            return XCTFail("no template element")
        }
        let big = scratch.appendingPathComponent("trazos.libreta")
        try Self.strokeArchive(to: big, notebook: notebook, element: element, pages: 100, perPage: 2000)
        let size = (try FileManager.default.attributesOfItem(atPath: big.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 80_000_000)

        let other = home.deletingLastPathComponent().appendingPathComponent("trazos-home")
        let (imported, importRSS) = try measured(["import", big.path], home: other)
        XCTAssertEqual(imported.status, 0, imported.stderr)
        XCTAssertEqual(imported.json["elementCount"]?.intValue, 200_000)
        XCTAssertEqual(imported.json["pageCount"]?.intValue, 100)
        let id = imported.json["notebook"]?["id"]?.stringValue ?? ""
        let back = scratch.appendingPathComponent("trazos-vuelta.libreta")
        let (exported, exportRSS) = try measured(["export", id, "-o", back.path], home: other)
        XCTAssertEqual(exported.status, 0, exported.stderr)
        print("[perf] .libreta with 200 000 strokes (\(size / 1_000_000) MB): import peak RSS \(importRSS / 1_048_576) MB, export \(exportRSS / 1_048_576) MB")
        let limit = 128 * 1024 * 1024
        XCTAssertGreaterThan(importRSS, 0)
        XCTAssertLessThan(importRSS, limit, "import peak RSS \(importRSS / 1_048_576) MB")
        XCTAssertLessThan(exportRSS, limit, "export peak RSS \(exportRSS / 1_048_576) MB")
        XCTAssertGreaterThan((try FileManager.default.attributesOfItem(atPath: back.path)[.size] as? Int) ?? 0, 80_000_000)
    }
}
