import Foundation

// Live stabilization (while the pen moves) and final smoothing (on commit), deterministic, identical in the Kotlin
// core (conformance/ink: `ink.stabilize`, `ink.smooth`, `ink.straightLine`).
//
// Pipeline: raw samples → streamline (exponential pull of the position, per sample) → smoothing passes (a [1 2 1]/4
// filter on x, y, pressure and tilt with the first and last samples fixed) → stored points. Azimuth and time are
// never filtered (time stays non-decreasing). The outline (InkGeometry) adds no further history-dependent
// filtering, so what is stored is exactly what is drawn.

/// Live input stabilizer for the wet stroke. Feed raw samples (coalesced touches / historical MotionEvent points)
/// with `add`; draw `points` (stabilized and smoothed so far) plus optional predicted samples; call `finish` on
/// pen-up to get the points to store (they go through `StrokeBlob.quantized` before rendering so the committed
/// stroke never shifts).
///
/// `points` always equals `InkSmoothing.smooth(streamlined, tool:)` of the streamlined samples so far, so the
/// committed stroke matches the wet one except for the catch-up sample `finish` appends.
public struct InkStabilizer: Sendable {
    public let tool: InkTool
    /// 0 = raw input, 1 = strongest stabilization (user setting; 0.5 = the tool's profile).
    public let strength: Double
    /// Stabilized points so far.
    public private(set) var points: [StrokePoint] = []
    /// Streamlined samples (before the smoothing passes).
    private var streamlined: [StrokePoint] = []
    private var lastRaw: StrokePoint?
    private let pull: Double
    private let passes: Int

    public init(tool: InkTool, strength: Double = 0.5) {
        self.tool = tool
        self.strength = strength.isFinite ? InkMath.clamp(strength, 0, 1) : 0.5
        let profile = InkGeometry.profile(for: tool)
        pull = InkStabilizer.pull(profile: profile, strength: self.strength)
        passes = InkSmoothing.passes(for: tool)
    }

    /// Fraction of the way the stabilized position stays behind: `clamp(streamline × 2 × strength, 0, 0.9)`.
    static func pull(profile: InkToolProfile, strength: Double) -> Double {
        InkMath.clamp(profile.streamline * 2 * strength, 0, 0.9)
    }

    /// Adds one raw sample; returns how many trailing points of `points` changed (the wet renderer redraws from
    /// `points.count - changed`). Non-finite samples are ignored (returns 0).
    @discardableResult
    public mutating func add(_ sample: StrokePoint) -> Int {
        guard sample.x.isFinite, sample.y.isFinite else { return 0 }
        lastRaw = sample
        var p = sample
        if let prev = streamlined.last {
            let k = 1 - pull
            p.x = prev.x + (sample.x - prev.x) * k
            p.y = prev.y + (sample.y - prev.y) * k
            if p.time < prev.time { p.time = prev.time }
        }
        streamlined.append(p)
        return refreshTail()
    }

    /// Final points of the stroke: catch-up to the last raw sample (appended when the streamlined position lags
    /// by more than 0.01 pt), then the smoothing passes.
    public mutating func finish() -> [StrokePoint] {
        if let raw = lastRaw, let last = streamlined.last, hypot(raw.x - last.x, raw.y - last.y) > 0.01 {
            var r = raw
            if r.time < last.time { r.time = last.time }
            streamlined.append(r)
            _ = refreshTail()
        }
        return points
    }

    /// Recomputes the trailing points that depend on the last streamlined sample; returns how many changed.
    private mutating func refreshTail() -> Int {
        let n = streamlined.count
        let changed = min(n, passes + 1)
        let from = n - changed
        if points.count > from { points.removeLast(points.count - from) }
        for i in from..<n { points.append(InkSmoothing.smoothed(streamlined, index: i, passes: passes)) }
        return changed
    }
}

public enum InkSmoothing {
    /// Smoothing passes of a tool: `floor(profile.smoothing × 4 + 0.5)`.
    public static func passes(for tool: InkTool) -> Int {
        Int((InkGeometry.profile(for: tool).smoothing * 4 + 0.5).rounded(.down))
    }

    /// Final smoothing applied on commit for `tool`: `passes(for:)` passes of `q[i] = (p[i−1] + 2 p[i] + p[i+1]) ×
    /// 0.25` over x, y, pressure and tilt; the first and last samples, azimuth and time are kept.
    public static func smooth(_ points: [StrokePoint], tool: InkTool) -> [StrokePoint] {
        smooth(points, passes: passes(for: tool))
    }

    static func smooth(_ points: [StrokePoint], passes: Int) -> [StrokePoint] {
        let n = points.count
        guard n >= 3, passes > 0 else { return points }
        var cur = points
        var next = points
        for _ in 0..<passes {
            for i in 1..<(n - 1) { next[i] = filtered(cur[i - 1], cur[i], cur[i + 1], keep: points[i]) }
            swap(&cur, &next)
            next = cur
        }
        return cur
    }

    /// One filtered sample (attributes not filtered come from `keep`).
    @inline(__always)
    static func filtered(_ a: StrokePoint, _ b: StrokePoint, _ c: StrokePoint, keep: StrokePoint) -> StrokePoint {
        var out = keep
        out.x = (a.x + 2 * b.x + c.x) * 0.25
        out.y = (a.y + 2 * b.y + c.y) * 0.25
        if let pa = a.pressure, let pb = b.pressure, let pc = c.pressure {
            out.pressure = (pa + 2 * pb + pc) * 0.25
        }
        out.tilt = (a.tilt + 2 * b.tilt + c.tilt) * 0.25
        return out
    }

    /// Sample `index` of `smooth(points, passes:)` computed on its own (same arithmetic, so it equals the batch
    /// result bit for bit). Used by the live stabilizer to refresh only the tail.
    static func smoothed(_ points: [StrokePoint], index: Int, passes: Int) -> StrokePoint {
        let n = points.count
        if passes == 0 || index == 0 || index == n - 1 || n < 3 { return points[index] }
        // Window of samples the result depends on, filtered level by level.
        let lo = max(0, index - passes), hi = min(n - 1, index + passes)
        var cur = Array(points[lo...hi])
        for _ in 0..<passes {
            var next = cur
            // Only indices that can still influence `index` need to be computed; endpoints of the whole stroke
            // stay fixed.
            for j in 0..<cur.count {
                let g = lo + j
                if g == 0 || g == n - 1 { continue }
                guard j > 0, j < cur.count - 1 else { continue }
                next[j] = filtered(cur[j - 1], cur[j], cur[j + 1], keep: points[g])
            }
            cur = next
        }
        return cur[index - lo]
    }

    /// Straight-line mode of the highlighter: the first and the last sample (each with its own attributes).
    public static func straightLine(_ points: [StrokePoint]) -> [StrokePoint] {
        guard let first = points.first, let last = points.last, points.count > 1 else { return points }
        return [first, last]
    }
}
