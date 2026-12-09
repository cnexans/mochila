import Foundation

/// Reader of the file `IdleProbe` writes (`LIENZO_IDLE_PROBE_LOG`), shared by the apps and the UI test
/// bundles (the idle guards `AppIdleUITests` on macOS and iPad). Pure Foundation.
struct IdleProbeSample: Equatable {
    /// Unix time of the sample.
    var time: Double
    /// Main run loop wake-ups in the second before `time` (the probe's own timer included).
    var wakeups: Int
    /// Animations running on any layer of the app's windows.
    var animations: Int
    /// Of those, the system's Liquid Glass tracking animations (`match-*`), which XCTest does not wait for.
    var glass: Int
    /// The wake-ups of that second per tenth of a second, oldest first (empty in logs written before
    /// the probe counted them).
    var tenths: [Int] = []
    /// The other animations: "<layer>/<delegate> <key> d=<duration> r=<repeats>" (up to 12).
    var others: [String]

    /// Animations other than the Liquid Glass tracking: what keeps XCUITest (and the GPU) waiting.
    var otherAnimations: Int { animations - glass }

    /// Parses one line `"<time> wakeups=<n> animations=<n> glass=<n>[ tenths=<n,…>][ <animation> | …]"`;
    /// nil if malformed (event lines included: `IdleProbeEvent` reads those).
    init?(line: String) {
        var fields = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        if fields.count > 4, fields[4].hasPrefix("tenths=") {
            let rest = fields[4].split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            tenths = rest[0].dropFirst("tenths=".count).split(separator: ",").compactMap { Int($0) }
            fields = Array(fields[0..<4]) + rest.dropFirst()
        }
        guard fields.count >= 4, let time = Double(fields[0]) else { return nil }
        func value(_ field: Substring, _ name: String) -> Int? {
            field.hasPrefix(name + "=") ? Int(field.dropFirst(name.count + 1)) : nil
        }
        guard let wakeups = value(fields[1], "wakeups"), let animations = value(fields[2], "animations"),
              let glass = value(fields[3], "glass") else { return nil }
        self.time = time
        self.wakeups = wakeups
        self.animations = animations
        self.glass = glass
        others = fields.count > 4
            ? fields[4].components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            : []
    }

    /// True when the app was idle during that second: at most `maxWakeups` main run loop wake-ups and no
    /// animation of its own.
    func isQuiet(maxWakeups: Int) -> Bool { wakeups <= maxWakeups && otherAnimations == 0 }

    /// Start of the first quiet second (`isQuiet`) that lies wholly after `time`, nil if none yet. The idle
    /// tests wait for it after the agent toast and highlight end: the toast's departure leaves a burst of
    /// wake-ups of variable length (docs/MOBILE_NOTES.md "Idle after an agent batch").
    static func firstQuietSecond(in samples: [IdleProbeSample], after time: Double, maxWakeups: Int) -> Double? {
        samples.first { $0.time - 1 >= time && $0.isQuiet(maxWakeups: maxWakeups) }.map { $0.time - 1 }
    }

    /// Every well-formed line of the probe file at `path` (empty if it does not exist yet).
    static func read(_ path: String) -> [IdleProbeSample] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { IdleProbeSample(line: String($0)) }
    }
}

/// A moment the app noted in the probe file (`IdleProbe.mark`): `"<time> event=<name>[ <detail>]"`.
struct IdleProbeEvent: Equatable {
    var time: Double
    var name: String
    var detail: String

    init?(line: String) {
        let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard fields.count >= 2, let time = Double(fields[0]), fields[1].hasPrefix("event=") else { return nil }
        self.time = time
        name = String(fields[1].dropFirst("event=".count))
        detail = fields.count > 2 ? String(fields[2]) : ""
    }

    /// Every event line of the probe file at `path`.
    static func read(_ path: String) -> [IdleProbeEvent] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { IdleProbeEvent(line: String($0)) }
    }
}
