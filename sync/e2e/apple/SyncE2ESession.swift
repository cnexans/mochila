import Foundation
import XCTest
#if os(iOS)
import UIKit
#endif

/// Device side of the e2e step protocol (sync/e2e/README.md «Step protocol») for the macOS and iPad apps of Libreta and
/// Lienzo. Compiled into each app's UI test bundle next to `SyncAccessibilityID.swift`; each bundle's
/// `SyncE2ESteps/test_session` creates one and calls `run()`.
///
/// The orchestrator passes `TEST_RUNNER_MOCHILA_E2E_DIR=<exchange dir>` (seen here as `MOCHILA_E2E_DIR`). Without it the
/// test does nothing and passes, so ordinary UI test runs are unaffected. The session launches the app once on the
/// throwaway library named in `config.json`, writes `ready.json`, then executes `cmd-<n>.json` in order, answering each
/// with `done-<n>.json` and a screenshot `shots/<n>-<step>.png`, until `quit`. A step that cannot complete answers
/// `ok: false` with the reason; it never aborts the loop (the orchestrator decides).
///
/// Test-environment substitutes (Debug builds, `MOCHILA_SYNC_E2E=1`, never product behavior): the QR payload is read
/// from the QR's accessibility value and a scanned payload is typed into `sync.e2e.qrInput`; the controller reads
/// `MOCHILA_SYNC_PORT`, `MOCHILA_SYNC_ENDPOINT`, `MOCHILA_SYNC_FREE_MB`, `MOCHILA_SYNC_DEVICE_NAME` and
/// `MOCHILA_SYNC_DIAGNOSTICS`.
@MainActor
final class SyncE2ESession {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    let test: XCTestCase
    let dir: URL
    let config: [String: Any]
    let app = XCUIApplication()
    private let homeKey: String
    private let environment: [String: String]
    private let arguments: [String]
    /// The running step's `<seq>-<step>` and the extra screenshots it took before acting (e.g. «Qué sincronizar» before
    /// approving); answered as `screenshots` next to the after-step `screenshot`.
    private var shotPrefix = ""
    private var stepShots: [String] = []

    /// Nil outside the harness (no `MOCHILA_E2E_DIR`): the calling test returns and passes.
    init?(test: XCTestCase, homeKey: String, environment: [String: String], arguments: [String]) {
        guard let path = ProcessInfo.processInfo.environment["MOCHILA_E2E_DIR"], !path.isEmpty else { return nil }
        self.test = test
        dir = URL(fileURLWithPath: path, isDirectory: true)
        let data = (try? Data(contentsOf: dir.appendingPathComponent("config.json"))) ?? Data("{}".utf8)
        config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        self.homeKey = homeKey
        self.environment = environment
        self.arguments = arguments
    }

    private func setting(_ key: String) -> String? {
        guard let v = config[key], !(v is NSNull) else { return nil }
        return "\(v)"
    }

    /// The app's environment: the throwaway library and the Debug-only sync hooks.
    var launchEnvironment: [String: String] {
        var env = environment
        env[homeKey] = setting("home")
        env["MOCHILA_SYNC_E2E"] = "1"
        let hooks = ["port": "MOCHILA_SYNC_PORT", "endpoint": "MOCHILA_SYNC_ENDPOINT", "peerEndpoint": "MOCHILA_SYNC_PEER_ENDPOINT",
                     "freeMB": "MOCHILA_SYNC_FREE_MB", "deviceName": "MOCHILA_SYNC_DEVICE_NAME",
                     "diagnostics": "MOCHILA_SYNC_DIAGNOSTICS"]
        for (key, name) in hooks { if let v = setting(key) { env[name] = v } }
        // The identity outlives a relaunch (the offline-conflict restart), as the Keychain does for a real app.
        if let home = setting("home") { env["MOCHILA_SYNC_KEY_DIR"] = home + ".sync-key" }
        return env
    }

    // MARK: Loop

    func run() {
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("shots"), withIntermediateDirectories: true)
        var readyError: String?
        do { try launch() } catch { readyError = "\(error)" }
        write("ready.json", ["ok": readyError == nil, "error": readyError ?? NSNull(), "platform": platform])
        var seq = 1
        let idle = Double(setting("idleSeconds") ?? "") ?? 3600
        while true {
            let cmdURL = dir.appendingPathComponent("cmd-\(seq).json")
            let deadline = Date().addingTimeInterval(idle)
            var cmd: [String: Any]?
            while cmd == nil {
                if let data = try? Data(contentsOf: cmdURL) { cmd = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
                if cmd == nil {
                    if Date() > deadline { return }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                }
            }
            let step = cmd?["step"] as? String ?? "?"
            let args = cmd?["args"] as? [String: Any] ?? [:]
            let timeout = (cmd?["timeout"] as? NSNumber)?.doubleValue ?? 120
            var answer: [String: Any] = ["seq": seq, "step": step]
            shotPrefix = "\(seq)-\(step)"
            stepShots = []
            do {
                answer["out"] = try perform(step, args, timeout: timeout)
                answer["ok"] = true
            } catch {
                answer["ok"] = false
                answer["error"] = "\(error)"
            }
            if step != "quit" {
                let shot = "\(seq)-\(step).png"
                screenshot(shot)
                answer["screenshot"] = shot
                if !stepShots.isEmpty { answer["screenshots"] = stepShots }
            }
            write("done-\(seq).json", answer)
            if step == "quit" { return }
            seq += 1
        }
    }

    private var platform: String {
        #if os(macOS)
        "mac"
        #else
        "ipad"
        #endif
    }

    private func write(_ name: String, _ object: [String: Any]) {
        let url = dir.appendingPathComponent(name)
        let tmp = dir.appendingPathComponent(name + ".tmp")
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        try? data.write(to: tmp)
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
        if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.moveItem(at: tmp, to: url) }
    }

    /// A screenshot in the middle of the step (`<seq>-<step>-<label>.png`), before the step changes the screen.
    func snap(_ label: String) {
        let name = "\(shotPrefix)-\(label).png"
        screenshot(name)
        stepShots.append(name)
    }

    func screenshot(_ name: String) {
        #if os(macOS)
        // Only the app's own window: a full-screen capture on the Mac shows other apps and system dialogs (security
        // round 1). Without a window there is no PNG for this step; the orchestrator tolerates a missing one.
        guard app.state == .runningForeground, app.windows.firstMatch.exists else { return }
        let image = app.windows.firstMatch.screenshot()
        #else
        let image = app.state == .runningForeground && app.windows.firstMatch.exists
            ? app.windows.firstMatch.screenshot() : XCUIScreen.main.screenshot()
        #endif
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
        #if os(iOS)
        let png = Self.upright(image.image, XCUIDevice.shared.orientation).pngData()
        #else
        let png: Data? = image.pngRepresentation
        #endif
        try? png?.write(to: dir.appendingPathComponent("shots").appendingPathComponent(name))
    }

    #if os(iOS)
    /// The screenshot as the user sees it: landscape content comes back in the portrait frame buffer (or with an
    /// orientation flag that `pngRepresentation` drops), which made iPad step PNGs rotated by 90°.
    static func upright(_ image: UIImage, _ orientation: UIDeviceOrientation) -> UIImage {
        if image.imageOrientation != .up {
            return UIGraphicsImageRenderer(size: image.size).image { _ in image.draw(at: .zero) }
        }
        guard orientation.isLandscape, image.size.width < image.size.height else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let size = CGSize(width: image.size.height, height: image.size.width)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            if orientation == .landscapeLeft {
                // Home button on the right: the content's top is the buffer's right edge; turn it counterclockwise.
                cg.translateBy(x: 0, y: size.height)
                cg.rotate(by: -.pi / 2)
            } else {
                cg.translateBy(x: size.width, y: 0)
                cg.rotate(by: .pi / 2)
            }
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
    #endif

    // MARK: Steps

    private func perform(_ step: String, _ a: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        let peer = a["peer"] as? String ?? ""
        switch step {
        case "enable": return try enable()
        case "showQR": return try showQR()
        case "injectQR": return try injectQR(a["payload"] as? String ?? "")
        case "startCode": return try startCode(timeout)
        case "confirm": return try confirm(accept: a["accept"] as? Bool ?? true, timeout)
        case "peers": return ["pins": peers()]
        case "awaiting": return try awaiting(peer)
        case "offer": return try offer(peer, title: a["title"] as? String ?? "", reduce: a["reduce"] as? Bool ?? false)
        case "accept": return try accept(peer, title: a["title"] as? String, timeout)
        case "syncNow": return try syncNow(peer, optional: a["optional"] as? Bool ?? false)
        case "waitUpToDate": return try waitUpToDate(peer, allowPending: a["allowPending"] as? Bool ?? false, timeout)
        case "revoke": return try revoke(peer, title: a["title"] as? String ?? "")
        case "pause": return try pause(peer, paused: a["paused"] as? Bool ?? true)
        case "status": return try status(peer)
        case "reviews": return try reviews(peer, timeout)
        case "resolve": return try resolve(peer, title: a["title"] as? String ?? "", choice: a["choice"] as? String ?? "", timeout)
        case "relaunch":
            // The offline-conflict review must survive a restart: a new app process on the same library.
            app.terminate()
            try launch()
            return [:]
        case "screenshot": return try screenshotStep(name: a["name"] as? String ?? "", title: a["title"] as? String ?? "")
        case "quit":
            app.terminate()
            return [:]
        case "seed", "edit":
            throw Failure("\(step) runs on the host (the app's CLI on this library), not in the UI test")
        default: throw Failure("unknown step \(step)")
        }
    }

    func launch() throws {
        app.launchEnvironment = launchEnvironment
        app.launchArguments = arguments
        #if os(iOS)
        XCUIDevice.shared.orientation = .landscapeLeft  // the sidebar is collapsed in portrait
        #endif
        app.launch()
        guard app.wait(for: .runningForeground, timeout: 30) else { throw Failure("the app did not reach the foreground") }
        _ = try wait(SyncAccessibilityID.sidebarThisDevice, 60)
    }

    private func enable() throws -> [String: Any] {
        try tap(SyncAccessibilityID.sidebarThisDevice)
        if element(SyncAccessibilityID.enable).waitForExistence(timeout: 5) { try tap(SyncAccessibilityID.enable) }
        _ = try wait(SyncAccessibilityID.sidebarPair, 30)
        return [:]
    }

    private func openPairing() throws {
        try tap(SyncAccessibilityID.sidebarPair)
    }

    private func showQR() throws -> [String: Any] {
        try openPairing()
        try tap(SyncAccessibilityID.pairShowQR)
        let qr = try wait(SyncAccessibilityID.pairQR, 30)
        // The Debug-only payload text (macOS does not expose the QR image's accessibility value as a string), then the
        // image's value (iOS).
        let hidden = element(SyncAccessibilityID.e2eQRPayload)
        var payload = ""
        _ = waitUntil(15) {
            let candidates = hidden.exists ? [hidden.label, hidden.value as? String ?? "", self.text(hidden)] : []
            payload = (candidates + [qr.value as? String ?? ""]).first { $0.hasPrefix("mochila-sync:") } ?? ""
            return !payload.isEmpty
        }
        guard payload.hasPrefix("mochila-sync:") else {
            throw Failure("the QR exposes no payload (is this a Debug build with MOCHILA_SYNC_E2E=1?)")
        }
        return ["payload": payload]
    }

    private func injectQR(_ payload: String) throws -> [String: Any] {
        try openPairing()
        if !element(SyncAccessibilityID.e2eQRInput).waitForExistence(timeout: 5),
           element(SyncAccessibilityID.pairScan).exists {
            try tap(SyncAccessibilityID.pairScan)
        }
        let field = try wait(SyncAccessibilityID.e2eQRInput, 15)
        // The field is read back before «Usar»: a keyboard suggestion or smart punctuation that changed one character
        // (exp, ch) made the pairing fail later as «La vinculación venció». One retype, then a precise failure.
        var typed = ""
        for _ in 0..<2 {
            click(field)
            clear(field)
            field.typeText(payload)
            typed = field.value as? String ?? ""
            if typed == payload { break }
        }
        guard typed == payload else {
            let at = Array(zip(typed, payload)).firstIndex { $0.0 != $0.1 } ?? min(typed.count, payload.count)
            throw Failure("the typed QR payload differs from the shown one at character \(at) (\(typed.count) vs \(payload.count) characters)")
        }
        try tap(SyncAccessibilityID.e2eQRSubmit)
        return [:]
    }

    /// Empties a text field (whatever an earlier attempt left in it).
    private func clear(_ field: XCUIElement) {
        let current = field.value as? String ?? ""
        guard !current.isEmpty, current != field.placeholderValue else { return }
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        #else
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        #endif
    }

    private func startCode(_ timeout: TimeInterval) throws -> [String: Any] {
        try openPairing()
        try tap(SyncAccessibilityID.pairCode)
        let value = try wait(SyncAccessibilityID.pairCodeValue, timeout)
        var code = ""
        _ = waitUntil(timeout) {
            code = self.text(value).filter(\.isNumber)
            return code.count == 6
        }
        guard code.count == 6 else { throw Failure("no six-digit code on screen («\(text(value))»)") }
        return ["code": code]
    }

    /// Approves the other device: «Los códigos coinciden» (code). QR pairing has no approval button (showing the QR is
    /// the approval): it goes straight to paired, so a listed device completes the step. A pairing that fails shows
    /// `sync.pair.message`, which becomes the step's error.
    private func confirm(accept: Bool, _ timeout: TimeInterval) throws -> [String: Any] {
        let button = element(accept ? SyncAccessibilityID.pairAccept : SyncAccessibilityID.pairReject)
        let message = element(SyncAccessibilityID.pairMessage)
        _ = waitUntil(timeout) { button.exists || !self.peers().isEmpty || (message.exists && !self.text(message).isEmpty) }
        guard button.exists else {
            if !peers().isEmpty { return ["code": ""] }
            throw Failure("pairing failed: " + (message.exists ? text(message) : "no approval was offered in \(Int(timeout)) s"))
        }
        let code = element(SyncAccessibilityID.pairCodeValue)
        let shown = code.exists ? text(code).filter(\.isNumber) : ""
        click(button)
        let paired = waitUntil(timeout) {
            !self.peers().isEmpty || (message.exists && !self.text(message).isEmpty && !button.exists)
        }
        if !paired || peers().isEmpty {
            throw Failure("pairing failed: " + (message.exists ? text(message) : "no paired device after approving"))
        }
        return ["code": shown]
    }

    private func peers() -> [String] {
        let prefix = SyncAccessibilityID.sidebarDevice("")
        let query = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        return Array(Set(query.allElementsBoundByIndex.map { String($0.identifier.dropFirst(prefix.count)) })).sorted()
    }

    private func openDevice(_ pin: String) throws {
        try tap(SyncAccessibilityID.sidebarDevice(pin))
    }

    private func selectionItem(_ title: String, _ timeout: TimeInterval = 20) throws -> XCUIElement {
        let prefix = SyncAccessibilityID.selectionItem("")
        let query = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND (label CONTAINS %@ OR value CONTAINS %@)", prefix, title, title))
        let item = query.firstMatch
        guard item.waitForExistence(timeout: timeout) else { throw Failure("«\(title)» is not in «Qué sincronizar»") }
        return item
    }

    private func saveSelection() throws {
        let primary = try wait(SyncAccessibilityID.selectionPrimary, 15)
        // The read-only approval of a peer's proposal is its own confirmation: «Aprobar» opens no sheet.
        let direct = text(primary) == "Aprobar"
        try tap(SyncAccessibilityID.selectionPrimary)
        if !direct, element(SyncAccessibilityID.confirmApprove).waitForExistence(timeout: 10) { try tap(SyncAccessibilityID.confirmApprove) }
    }

    /// One proposer after pairing: whether this side waits for the peer to choose («Esperando a que … elija qué
    /// sincronizar»), with a screenshot of the screen that says so.
    private func awaiting(_ pin: String) throws -> [String: Any] {
        try openDevice(pin)
        let waiting = element(SyncAccessibilityID.selectionAwaiting).waitForExistence(timeout: 5)
        snap("awaiting")
        return ["waiting": waiting]
    }

    /// From the device's status screen to «Qué sincronizar» («Elegir contenido» or «Editar»; on the waiting side
    /// «Elegir desde este dispositivo», which ends the wait with its own draft).
    private func openSelection(_ pin: String) throws {
        try openDevice(pin)
        if !element(SyncAccessibilityID.selectionPrimary).waitForExistence(timeout: 5) {
            for id in [SyncAccessibilityID.selectionAwaitingChoose, SyncAccessibilityID.statusChoose,
                       SyncAccessibilityID.statusEdit] where element(id).exists {
                try tap(id)
                break
            }
        }
        _ = try wait(SyncAccessibilityID.selectionPrimary, 15)
    }

    /// «Qué sincronizar»'s capacity lines (shown before approval) and whether approval is blocked: a device short of
    /// space, a deficit line, or the disabled «Sin espacio» primary button.
    private func selectionCapacity() -> (capacity: [[String: Any]], blocked: Bool) {
        _ = element(SyncAccessibilityID.selectionCapacityLocal).waitForExistence(timeout: 10)
        let capacity = [SyncAccessibilityID.selectionCapacityLocal, SyncAccessibilityID.selectionCapacityRemote]
            .map(element).filter(\.exists)
            // macOS exposes a static text's string as its value, not its label (the iPad as its label): read either.
            // Readiness comes from the line's text (needed ≤ free): no platform exposes a state for it.
            .map { e -> [String: Any] in
                let line = self.text(e)
                return ["text": line, "ready": SyncAccessibilityID.capacityLineReady(line)]
            }
        let primary = element(SyncAccessibilityID.selectionPrimary)
        let blocked = capacity.contains(where: { $0["ready"] as? Bool == false })
            || element(SyncAccessibilityID.selectionDeficit).exists
            || (primary.exists && (!primary.isEnabled || text(primary) == "Sin espacio"))
        return (capacity, blocked)
    }

    /// Makes sure `item` is ticked (the selection rows' accessibility value is «Seleccionado» / «Sin seleccionar»).
    private func ensureSelected(_ item: XCUIElement, _ title: String) throws {
        if (item.value as? String) != SyncAccessibilityID.checkedValue {
            _ = reveal(item)
            click(item)
        }
        guard waitUntil(5, { (item.value as? String) == SyncAccessibilityID.checkedValue }) else {
            throw Failure("«\(title)» did not stay selected in «Qué sincronizar»")
        }
    }

    /// The read-only «… propone sincronizar» row of `title`: it cannot be ticked here (clicking does nothing), so it is
    /// checked, not toggled. The iPad reads the row's value; macOS exposes no value for this non-interactive row, so it
    /// reads the selected trait and otherwise accepts the listed row (the proposal lists what the peer proposes).
    private func ensureProposed(_ item: XCUIElement, _ title: String) throws {
        switch item.value as? String {
        case SyncAccessibilityID.checkedValue?: return
        case SyncAccessibilityID.uncheckedValue?: throw Failure("«\(title)» is listed but not proposed in «… propone sincronizar»")
        default:
            if item.isSelected { return }
            guard text(item).contains(title) else { throw Failure("«\(title)» is not in «… propone sincronizar»") }
        }
    }

    /// Ticks the document, reads «Qué sincronizar»'s capacity lines (shown before approval, and screenshotted) and
    /// approves. With a device short of space («Sin espacio») it answers `blocked` without approving and cancels the
    /// draft («Cancelar»), so a later offer starts from the saved selection. With `reduce` it first unticks the document
    /// again (PRD «reduce the selection and retry») and answers in `reduced` whether approval came back.
    private func offer(_ pin: String, title: String, reduce: Bool) throws -> [String: Any] {
        try openSelection(pin)
        do {
            return try offerOnOpenSelection(title: title, reduce: reduce)
        } catch {
            // A failed offer must not leave the draft open: an open draft does not list items created after it opened,
            // so the next offer (the conflict) would not find its document (fix-3, ipad-ipad/ab).
            let cancel = element(SyncAccessibilityID.selectionCancel)
            if cancel.exists { click(cancel) }
            throw error
        }
    }

    private func offerOnOpenSelection(title: String, reduce: Bool) throws -> [String: Any] {
        let item = try selectionItem(title)
        try ensureSelected(item, title)
        let (capacity, blocked) = selectionCapacity()
        snap("selection")
        guard blocked else {
            try saveSelection()
            return ["capacity": capacity]
        }
        var out: [String: Any] = ["capacity": capacity, "blocked": true]
        if reduce {
            if (item.value as? String) == SyncAccessibilityID.checkedValue {
                _ = reveal(item)
                click(item)
            }
            _ = waitUntil(10) { !self.selectionCapacity().blocked }
            let after = selectionCapacity()
            let primary = element(SyncAccessibilityID.selectionPrimary)
            snap("reduced")
            out["reduced"] = ["capacity": after.capacity,
                              "blocked": after.blocked || !primary.isEnabled || text(primary) == "Sin espacio"]
        }
        try tap(SyncAccessibilityID.selectionCancel)
        return out
    }

    /// «Pausar» / «Reanudar» on the device's status screen.
    private func pause(_ pin: String, paused: Bool) throws -> [String: Any] {
        try openDevice(pin)
        let button = try wait(SyncAccessibilityID.statusPause, 15)
        let want = paused ? "Reanudar" : "Pausar"
        if text(button) != want { click(button) }
        guard waitUntil(10, { self.text(button) == want }) else { throw Failure("«\(want)» did not appear («\(text(button))»)") }
        return ["paused": paused]
    }

    /// Approves the other device's proposal: wait for it («Revisar» on the status screen), check the offered item on
    /// the read-only «… propone sincronizar» screen, read the capacity lines (screenshot before tapping), then
    /// «Aprobar» (no second sheet). Like
    /// `offer`, a device short of space answers `blocked` without approving; a selection that would save nothing
    /// («Guardar sin sincronizar») fails. The step ends only once the grant is active on this side: no proposal on the
    /// device's status screen and no «Esperando la aprobación».
    private func accept(_ pin: String, title: String?, _ timeout: TimeInterval) throws -> [String: Any] {
        let approve = element(SyncAccessibilityID.confirmApprove)
        var capacity: [[String: Any]] = []
        if approve.exists {
            snap("confirm")
            click(approve)
        } else {
            // The peer's proposal arrives with its round: wait for it on the status screen («Revisar») instead of
            // opening a selection here, which on a waiting side would choose from this device instead.
            try openDevice(pin)
            let review = element(SyncAccessibilityID.statusProposal)
            guard review.waitForExistence(timeout: timeout) else {
                throw Failure("no proposal from the other device arrived (still «Esperando a que … elija qué sincronizar»?)")
            }
            click(review)
            _ = try wait(SyncAccessibilityID.selectionPrimary, 15)
            if let title, !title.isEmpty {
                let item = try selectionItem(title, timeout)
                if element(SyncAccessibilityID.selectionApproval).exists {
                    try ensureProposed(item, title)
                } else {
                    try ensureSelected(item, title)
                }
            }
            let read = selectionCapacity()
            capacity = read.capacity
            snap("selection")
            if read.blocked { return ["capacity": capacity, "blocked": true] }
            let primary = element(SyncAccessibilityID.selectionPrimary)
            if text(primary) == "Guardar sin sincronizar" {
                throw Failure("nothing is selected in «Qué sincronizar»: approving would save an empty selection")
            }
            try saveSelection()
        }
        try openDevice(pin)
        let pending = [SyncAccessibilityID.statusProposal, SyncAccessibilityID.selectionWaiting].map(element)
        guard waitUntil(min(timeout, 60), { !pending.contains(where: \.exists) }) else {
            throw Failure("the selection is not active after approving (a proposal or «Esperando la aprobación» remains)")
        }
        return ["capacity": capacity]
    }

    /// `optional`: after a revoke the status screen offers no «Sincronizar ahora» (nothing is shared); that is reported
    /// as `skipped` instead of a failure.
    private func syncNow(_ pin: String, optional: Bool) throws -> [String: Any] {
        try openDevice(pin)
        if optional && !element(SyncAccessibilityID.statusSyncNow).waitForExistence(timeout: 5) {
            return ["skipped": true]
        }
        try tap(SyncAccessibilityID.statusSyncNow)
        return [:]
    }

    private func waitUpToDate(_ pin: String, allowPending: Bool, _ timeout: TimeInterval) throws -> [String: Any] {
        try openDevice(pin)
        let title = try wait(SyncAccessibilityID.statusTitle, 15)
        let ok = waitUntil(timeout) {
            let t = self.text(title)
            return t.hasPrefix("Al día") || (allowPending && (t.contains("pendientes") || t.contains("vinculado")))
        }
        guard ok else { throw Failure("still «\(text(title))» after \(Int(timeout)) s") }
        return ["title": text(title)]
    }

    private func revoke(_ pin: String, title: String) throws -> [String: Any] {
        try openDevice(pin)
        try tap(SyncAccessibilityID.statusEdit)
        let item = try selectionItem(title)
        _ = reveal(item)
        click(item)
        try saveSelection()
        return [:]
    }

    private func status(_ pin: String) throws -> [String: Any] {
        try openDevice(pin)
        return ["title": text(try wait(SyncAccessibilityID.statusTitle, 15)),
                "detail": element(SyncAccessibilityID.statusDetail).exists ? text(element(SyncAccessibilityID.statusDetail)) : ""]
    }

    /// The «Revisar versiones» rows on the device's status screen (their combined labels name the document).
    private func reviews(_ pin: String, _ timeout: TimeInterval) throws -> [String: Any] {
        try openDevice(pin)
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "sync.review.row."))
        _ = waitUntil(min(timeout, 30)) { rows.count > 0 }
        snap("reviews")
        return ["titles": rows.allElementsBoundByIndex.map { text($0) }]
    }

    /// «Revisar» on the review row naming `title` → «Revisar versiones» (screenshot) → a version (`mine`: this device,
    /// `theirs`: the other one, `both`) → «Aplicar decisión». Ends when the row is gone from the status screen.
    private func resolve(_ pin: String, title: String, choice: String, _ timeout: TimeInterval) throws -> [String: Any] {
        try openDevice(pin)
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "sync.review.row."))
        let named = { rows.allElementsBoundByIndex.first { self.text($0).contains(title) } }
        guard waitUntil(min(timeout, 60), { named() != nil }), let row = named() else {
            throw Failure("no «Revisar versiones» row names «\(title)»")
        }
        let id = String(row.identifier.dropFirst("sync.review.row.".count))
        try tap(SyncAccessibilityID.reviewOpen(id))
        let apply = try wait(SyncAccessibilityID.reviewApply, 15)
        // «Esperando la otra versión» keeps «Aplicar decisión» disabled until both inputs are durable.
        guard waitUntil(timeout, { apply.isEnabled }) else { throw Failure("«Aplicar decisión» stayed disabled (waiting)") }
        let pick: String
        switch choice {
        case "mine": pick = SyncAccessibilityID.reviewLocal
        case "theirs": pick = SyncAccessibilityID.reviewRemote
        case "both": pick = SyncAccessibilityID.reviewBoth
        default: throw Failure("unknown review choice \(choice)")
        }
        try tap(pick)
        let outcome = element(SyncAccessibilityID.reviewOutcome).exists ? text(element(SyncAccessibilityID.reviewOutcome)) : ""
        snap("review")
        try tap(SyncAccessibilityID.reviewApply)
        let row2 = element(SyncAccessibilityID.reviewRow(id))
        guard waitUntil(min(timeout, 60), { !row2.exists }) else { throw Failure("the review row stayed after «Aplicar decisión»") }
        return ["resolved": true, "outcome": outcome]
    }

    // MARK: UI helpers (non-asserting: a failed step reports, the loop goes on)

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func text(_ e: XCUIElement) -> String { e.label.isEmpty ? (e.value as? String ?? "") : e.label }

    @discardableResult
    func wait(_ id: String, _ timeout: TimeInterval) throws -> XCUIElement {
        let e = element(id)
        guard e.waitForExistence(timeout: timeout) else { throw Failure("\(id) did not appear in \(Int(timeout)) s") }
        return e
    }

    func tap(_ id: String, timeout: TimeInterval = 15) throws {
        let e = try wait(id, timeout)
        // Below the fold of the sync screen's ScrollView (e.g. «Guardar» under a long selection) it is not hittable
        // until scrolled into view.
        guard waitUntil(3, { e.isHittable }) || reveal(e) else { throw Failure("\(id) is not hittable") }
        click(e)
    }

    /// Scrolls the sync screen until `e` is hittable (towards it: up when it is above the visible area, else down).
    @discardableResult
    func reveal(_ e: XCUIElement, attempts: Int = 8) -> Bool {
        if e.isHittable { return true }
        let screen = element(SyncAccessibilityID.screen)
        guard screen.exists else { return false }
        for _ in 0..<attempts {
            let above = e.frame.maxY < screen.frame.minY
            #if os(macOS)
            screen.scroll(byDeltaX: 0, deltaY: above ? 200 : -200)
            #else
            if above { screen.swipeDown() } else { screen.swipeUp() }
            #endif
            if waitUntil(1, { e.isHittable }) { return true }
        }
        return e.isHittable
    }

    /// The `screenshot` step: a named screenshot, and with a `title`, whether the scope-exit notice
    /// («Fuera de la selección», `sync.detached.<doc>`) naming it is on screen.
    private func screenshotStep(name: String, title: String) throws -> [String: Any] {
        guard !title.isEmpty else {
            if !name.isEmpty { snap(name) }
            return [:]
        }
        let notices = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "sync.detached."))
        let named = { () -> XCUIElement? in
            notices.allElementsBoundByIndex.first { n in
                n.label.contains(title) || n.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", title, title)).count > 0
            }
        }
        _ = waitUntil(15) { named() != nil }
        if let notice = named() { reveal(notice) }
        if !name.isEmpty { snap(name) }
        return ["notice": named() != nil]
    }

    func click(_ e: XCUIElement) {
        #if os(macOS)
        e.click()
        #else
        e.tap()
        #endif
    }

    func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return condition()
    }
}
