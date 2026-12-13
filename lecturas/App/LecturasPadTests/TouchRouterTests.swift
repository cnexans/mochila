import CoreGraphics
import XCTest

/// The iPad's touch decisions (docs/SPEC.md «Tools», D28 palm rejection, D29 «Anotar con el dedo», D30 multi-finger
/// taps) on synthetic contact sequences.
final class TouchRouterTests: XCTestCase {
    private func c(_ id: Int, _ kind: TouchKind, _ x: CGFloat, _ y: CGFloat, _ t: TimeInterval, r: Double = 20) -> Contact {
        Contact(id: id, kind: kind, location: CGPoint(x: x, y: y), time: t, majorRadius: r)
    }

    private func drags(_ events: [SurfaceEvent]) -> [SurfaceDrag] {
        events.compactMap { if case .ended(let d) = $0 { return d } else { return nil } }
    }

    func test_pencilUsesTheToolAndTheFingerNavigates() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: false))
        var out = r.began(c(1, .pencil, 10, 10, 1))
        out += r.moved(c(1, .pencil, 80, 10, 1.05))
        out += r.ended(c(1, .pencil, 120, 10, 1.1))
        XCTAssertEqual(drags(out).map(\.role), [.tool])
        XCTAssertEqual(drags(out).first?.tapCount, 0)
        out = r.began(c(2, .finger, 10, 10, 3))
        out += r.moved(c(2, .finger, 200, 10, 3.1))
        out += r.ended(c(2, .finger, 260, 10, 3.15))
        XCTAssertEqual(drags(out).map(\.role), [.navigate], "a finger always navigates (RFC)")
        XCTAssertEqual(drags(out).first.map { Int($0.translation.width) }, 250)
    }

    func test_manoMakesEveryContactNavigate() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: true, fingerAnnotates: true))
        var out = r.began(c(1, .pencil, 300, 100, 1))
        out += r.ended(c(1, .pencil, 100, 100, 1.1))
        out += r.began(c(2, .finger, 300, 100, 2))
        out += r.ended(c(2, .finger, 100, 100, 2.1))
        XCTAssertEqual(drags(out).map(\.role), [.navigate, .navigate], "Mano: the Pencil turns pages and never marks (CA4)")
    }

    func test_D29_fingerAnnotatesWhenTheSettingIsOn() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: false, fingerAnnotates: true))
        var out = r.began(c(1, .finger, 10, 10, 1))
        out += r.ended(c(1, .finger, 100, 10, 1.1))
        XCTAssertEqual(drags(out).map(\.role), [.tool])
        XCTAssertEqual(SurfacePolicy(handTool: false, fingerAnnotates: true).scrollTouchesRequired, 2, "two fingers scroll")
        XCTAssertEqual(SurfacePolicy(handTool: false).scrollTouchesRequired, 1)
    }

    func test_D28_palmsAndFingersNearThePencilAreIgnored() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: false))
        var out = r.began(c(1, .pencil, 10, 10, 1))
        // The palm lands while the Pencil writes: never an event, never cancels the stroke.
        out += r.began(c(2, .finger, 400, 500, 1.05, r: 60))
        out += r.moved(c(2, .finger, 380, 500, 1.08, r: 60))
        out += r.moved(c(1, .pencil, 50, 10, 1.1))
        out += r.ended(c(2, .finger, 380, 500, 1.12, r: 60))
        out += r.ended(c(1, .pencil, 90, 10, 1.2))
        XCTAssertEqual(out.filter { if case .cancelled = $0 { return true } else { return false } }.count, 0)
        XCTAssertEqual(drags(out).map(\.kind), [.pencil])
        // A finger 0.2 s after the Pencil lifted: ignored. 0.4 s after: a tap.
        XCTAssertTrue(r.began(c(3, .finger, 10, 10, 1.4)).isEmpty)
        XCTAssertTrue(r.ended(c(3, .finger, 10, 10, 1.45)).isEmpty)
        XCTAssertFalse(r.acceptsFinger(at: 1.45, majorRadius: 20))
        XCTAssertTrue(r.acceptsFinger(at: 1.6, majorRadius: 20))
        XCTAssertFalse(r.acceptsFinger(at: 5, majorRadius: 45), "a 45 pt contact is a palm")
        out = r.began(c(4, .finger, 10, 10, 1.6)) + r.ended(c(4, .finger, 11, 10, 1.65))
        XCTAssertEqual(drags(out).map(\.tapCount), [1])
    }

    func test_thePencilTakesOverAFingerGesture() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: false))
        var out = r.began(c(1, .finger, 10, 10, 1))
        out += r.began(c(2, .pencil, 50, 50, 1.02))
        XCTAssertEqual(out.count, 3)
        if case .cancelled = out[1] {} else { XCTFail("the finger gesture should be cancelled: \(out)") }
        if case .began(let d) = out[2] { XCTAssertEqual(d.kind, .pencil) } else { XCTFail() }
    }

    func test_D30_twoAndThreeFingerTaps() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: false))
        var out = r.began(c(1, .finger, 100, 100, 1))
        out += r.began(c(2, .finger, 160, 100, 1.02))
        out += r.ended(c(1, .finger, 101, 100, 1.15))
        out += r.ended(c(2, .finger, 160, 101, 1.16))
        XCTAssertEqual(out.last, .multiTap(2))
        XCTAssertTrue(drags(out).isEmpty, "the first finger's gesture was cancelled, not a tap")
        out = r.began(c(3, .finger, 100, 100, 3)) + r.began(c(4, .finger, 140, 100, 3.01)) + r.began(c(5, .finger, 180, 100, 3.02))
        out += r.ended(c(3, .finger, 100, 100, 3.2)) + r.ended(c(4, .finger, 140, 100, 3.2)) + r.ended(c(5, .finger, 180, 100, 3.21))
        XCTAssertEqual(out.last, .multiTap(3))
        // Too slow, or moved (a two-finger pan): nothing.
        out = r.began(c(6, .finger, 100, 100, 5)) + r.began(c(7, .finger, 160, 100, 5.01))
        out += r.moved(c(6, .finger, 160, 100, 5.1))
        out += r.ended(c(6, .finger, 160, 100, 5.15)) + r.ended(c(7, .finger, 220, 100, 5.16))
        XCTAssertFalse(out.contains(.multiTap(2)))
        // Palms never count.
        out = r.began(c(8, .finger, 100, 100, 7)) + r.began(c(9, .finger, 300, 300, 7.01, r: 70))
        out += r.ended(c(8, .finger, 100, 100, 7.1)) + r.ended(c(9, .finger, 300, 300, 7.1, r: 70))
        XCTAssertFalse(out.contains(.multiTap(2)))
        XCTAssertEqual(drags(out).map(\.tapCount), [1], "the finger with a palm beside it is still a tap")
    }

    func test_doubleTapAndFling() {
        var r = TouchRouter(policy: SurfacePolicy(handTool: true))
        var out = r.began(c(1, .finger, 200, 200, 1)) + r.ended(c(1, .finger, 201, 200, 1.05))
        out += r.began(c(2, .finger, 205, 202, 1.2)) + r.ended(c(2, .finger, 205, 202, 1.25))
        XCTAssertEqual(drags(out).map(\.tapCount), [1, 2])
        // A quick 30 pt flick: under the 40 pt swipe, but its velocity predicts a turn.
        var d: [SurfaceEvent] = r.began(c(3, .finger, 300, 200, 3))
        d += r.moved(c(3, .finger, 290, 200, 3.01))
        d += r.moved(c(3, .finger, 280, 200, 3.02))
        d += r.ended(c(3, .finger, 270, 200, 3.03))
        let fling = drags(d).first!
        XCTAssertEqual(fling.tapCount, 0)
        XCTAssertLessThan(fling.predictedEndTranslation.width - fling.translation.width, -150)
    }

    func test_CA20_spaceTapTurnsAndHoldIsMano() {
        var s = SpaceKey()
        XCTAssertEqual(s.down(at: 1), .none)
        XCTAssertEqual(s.up(at: 1.1), .turn)
        _ = s.down(at: 2)
        XCTAssertEqual(s.still(at: 2.1), .none)
        XCTAssertEqual(s.still(at: 2.35), .startHand)
        XCTAssertEqual(s.still(at: 2.5), .none, "only once")
        XCTAssertEqual(s.up(at: 3), .endHand)
        _ = s.down(at: 4)
        XCTAssertEqual(s.still(at: 4.05, dragging: true), .startHand, "a drag during the press is Mano at once")
        XCTAssertEqual(s.up(at: 4.1), .endHand)
    }
}
