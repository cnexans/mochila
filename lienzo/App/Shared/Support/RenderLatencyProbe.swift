import Foundation
import Observation
import os
import SwiftUI

/// UI-test probe of pan / zoom smoothness (CA6), enabled only with `LIENZO_EXPOSE_TIMINGS=1` (the XCUITest
/// suite sets it; users never get it).
///
/// Each pan / zoom step (`AppModel.pan` / `zoom`) starts a sample; a main run loop observer ordered after Core
/// Animation's commit (`beforeWaiting`, last order) ends it once the frame showing the new viewport has been
/// built and committed. A sample is therefore the main-thread time from the gesture event to its frame: SwiftUI
/// body evaluation, layout of the visible cards and the commit. Several steps handled in the same run loop
/// pass make one sample (one frame). Time spent before the event is handled (XCUITest reading the accessibility
/// tree, for example) is not counted.
///
/// The samples are exposed through `RenderLatencyProbeView` as text: `"<total samples> <ms> <ms> …"` with the
/// last `capacity` samples, so a test reads the total before a gesture sequence and takes the newer samples.
@Observable
@MainActor
final class RenderLatencyProbe {
    static let shared = RenderLatencyProbe()
    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["LIENZO_EXPOSE_TIMINGS"] == "1"
    static let capacity = 256

    /// `"<total> <ms> <ms> …"` (newest last).
    private(set) var summary = "0"
    @ObservationIgnored private var samples: [Double] = []
    @ObservationIgnored private var total = 0
    @ObservationIgnored private var pendingStart: CFAbsoluteTime?
    @ObservationIgnored private var observer: CFRunLoopObserver?
    /// Every sample is also a "Pan/zoom frame" interval in Instruments' Points of Interest.
    @ObservationIgnored private let signposter = OSSignposter(subsystem: "dev.lienzo.Lienzo", category: .pointsOfInterest)
    @ObservationIgnored private var signpostState: OSSignpostIntervalState?

    /// Number of samples taken so far.
    var totalSamples: Int { total }

    /// The samples taken after the first `before` ones (at most the last `capacity`).
    func samples(since before: Int) -> [Double] { Array(samples.suffix(max(0, min(samples.count, total - before)))) }

    /// Called before the viewport changes for a pan / zoom step.
    func viewportWillChange() {
        guard Self.isEnabled else { return }
        installIfNeeded()
        if pendingStart == nil {
            pendingStart = CFAbsoluteTimeGetCurrent()
            signpostState = signposter.beginInterval("Pan/zoom frame")
        }
    }

    private func installIfNeeded() {
        guard observer == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, CFIndex.max) { _, _ in
            MainActor.assumeIsolated { RenderLatencyProbe.shared.frameCommitted() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    private func frameCommitted() {
        guard let start = pendingStart else { return }
        pendingStart = nil
        if let state = signpostState { signposter.endInterval("Pan/zoom frame", state) }
        signpostState = nil
        samples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
        total += 1
        // Published on the next pass: changing observed state from inside the commit observer would only be
        // picked up by the following frame anyway.
        let text = ([String(total)] + samples.map { String(format: "%.1f", $0) }).joined(separator: " ")
        DispatchQueue.main.async { self.summary = text }
    }
}

/// Invisible element exposing `RenderLatencyProbe.summary` to UI tests (`canvas.renderLatency`).
struct RenderLatencyProbeView: View {
    var body: some View {
        Text(RenderLatencyProbe.shared.summary)
            .font(.system(size: 1))
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityIdentifier(AccessibilityID.canvasRenderLatency)
    }
}
