import Foundation
import XCTest
@testable import MochilaSyncCore

final class AdmissionTests: XCTestCase {
    private func strings(_ value: SyncJSON?) throws -> [String] {
        try XCTUnwrap(value?.arrayValue).map { try XCTUnwrap($0.stringValue) }
    }

    /// Every session and plan of the shared corpus gets the expected outcome; plans are judged independently, so one
    /// unsupported record blocks only its own plan, and an upgrade admits a previously rejected plan.
    func test_corpusSessionsAndPlans() throws {
        let sessions = try XCTUnwrap(Corpus.json("admission/cases.json")["sessions"]?.arrayValue)
        var outcomes = Set<String>()
        for session in sessions {
            let name = try XCTUnwrap(session["name"]?.stringValue)
            let app = try XCTUnwrap(session["app"]?.stringValue)
            let admission: SyncTypeAdmission
            do {
                admission = try SyncTypeAdmission(app: app, local: strings(session["local"]),
                                                  remote: strings(session["remote"]))
            } catch let error as SyncTypeListError {
                XCTAssertEqual(error.code.rawValue, session["error"]?["code"]?.stringValue, name)
                XCTAssertEqual(error.path, session["error"]?["path"]?.stringValue, name)
                XCTAssertEqual(error.errorCode, .incompatible, name)
                outcomes.insert("session:\(error.code.rawValue)")
                continue
            }
            XCTAssertEqual(session["error"], .null, "\(name): expected a negotiation failure")
            XCTAssertEqual(admission.common, try strings(session["common"]), name)
            for plan in try XCTUnwrap(session["plans"]?.arrayValue) {
                let label = "\(name)/\(try XCTUnwrap(plan["name"]?.stringValue))"
                let direction = try XCTUnwrap(SyncPlanDirection(rawValue: try XCTUnwrap(plan["direction"]?.stringValue)))
                let required = try strings(plan["requiredTypes"])
                let before = admission.checkPlan(requiredTypes: required, direction: direction)
                var result = before
                if let file = plan["manifest"]?.stringValue {
                    let manifest = try SyncManifestCodec.decode(Corpus.data("manifests/valid/\(file)"),
                                                                expecting: SyncProtocolID(app: app))
                    result = admission.checkManifest(requiredTypes: required, manifest: manifest, direction: direction)
                    if before != nil { XCTAssertEqual(result, before, "\(label): the declared check runs first") }
                }
                if plan["expect"] == .null {
                    XCTAssertNil(result, label)
                    outcomes.insert("admitted")
                } else {
                    XCTAssertEqual(result?.reason.rawValue, plan["expect"]?["reason"]?.stringValue, label)
                    XCTAssertEqual(result?.type, plan["expect"]?["type"]?.stringValue, label)
                    XCTAssertEqual(result?.errorCode, .unsupportedType, label)
                    if let reason = result?.reason { outcomes.insert(reason.rawValue) }
                    if result?.reason == .undeclared || result?.reason == .overdeclared {
                        XCTAssertNil(before, "\(label): misdeclaration is only visible in the records")
                    }
                }
            }
        }
        let every = Set(SyncTypeRejection.Reason.allCases.map(\.rawValue) + ["admitted", "session:cross_app"])
        XCTAssertEqual(outcomes, every, "the corpus exercises every outcome")
    }

    func test_namespaceIsTheWholeFirstLabel() {
        XCTAssertTrue(SyncTypeAdmission.belongs("libreta.page.v1", to: "libreta"))
        XCTAssertFalse(SyncTypeAdmission.belongs("libretas.page.v1", to: "libreta"))
        XCTAssertFalse(SyncTypeAdmission.belongs("lib.page.v1", to: "libreta"))
        XCTAssertFalse(SyncTypeAdmission.belongs("libreta", to: "libreta"))
        XCTAssertFalse(SyncTypeAdmission.belongs("lienzo.note.v1", to: "libreta"))
    }

    /// The app allowlists in the repository are inside their own namespace, so a HELLO built from them is accepted.
    func test_appAllowlistsAdmitThemselves() throws {
        let repo = Corpus.root.deletingLastPathComponent().deletingLastPathComponent()
        for app in ["libreta", "lienzo"] {
            let text = try String(contentsOf: repo.appendingPathComponent("\(app)/conformance/sync-types.txt"),
                                  encoding: .utf8)
            let ids = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            XCTAssertFalse(ids.isEmpty, app)
            let admission = try SyncTypeAdmission(app: app, local: ids, remote: ids)
            XCTAssertNil(admission.checkPlan(requiredTypes: admission.common, direction: .incoming), app)
            let other = app == "libreta" ? "lienzo" : "libreta"
            XCTAssertThrowsError(try SyncTypeAdmission(app: other, local: [], remote: ids), app)
        }
    }
}
