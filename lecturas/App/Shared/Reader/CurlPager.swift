#if os(iOS)
import SwiftUI
import UIKit

/// «Pasar página: Curvar» on iPad (docs/APP_NOTES.md «Turning pages»): UIKit's page curl, which follows the finger
/// (and the Pencil under Mano) and finishes or springs back by the gesture's speed, as in Books. Each spread is a
/// hosted SwiftUI page; UIKit's own tap-to-turn is off (the reader's 18 % edge taps turn, with a curl). A turn the model
/// makes elsewhere (keys, edge taps, the scrubber's neighbours) curls too; jumps replace the page without animation.
struct CurlPager<Content: View>: UIViewControllerRepresentable {
    @ObservedObject var reader: ReaderModel
    let size: CGSize
    @ViewBuilder var content: (_ pages: [Int]) -> Content

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pvc = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                       options: [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)])
        pvc.isDoubleSided = false
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        pvc.view.backgroundColor = .clear
        for g in pvc.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
        context.coordinator.show(pages: reader.visiblePages, in: pvc, direction: nil)
        context.coordinator.configureGestures(pvc)
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        let c = context.coordinator
        let sizeChanged = c.parent.size != size
        c.parent = self
        c.configureGestures(pvc)
        let pages = reader.visiblePages
        guard pages != c.shown || sizeChanged else { return }
        guard !c.transitioning else { c.pendingUpdate = true; return }
        let old = c.shown.first ?? 0
        let new = pages.first ?? 0
        // A neighbour curls; anything farther (a jump) or a new size replaces the page at once.
        let neighbour = !sizeChanged && (c.isNext(pages) || c.isPrevious(pages))
        let reduce = UIAccessibility.isReduceMotionEnabled || AppEnvironment.forcedReduceMotion
        c.show(pages: pages, in: pvc, direction: neighbour && !reduce ? (new > old ? .forward : .reverse) : nil)
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: CurlPager
        /// The pages of the hosted current spread.
        var shown: [Int] = []
        /// The spreads before and after `shown` when it was put on screen (to tell a neighbour turn from a jump).
        private var before: [Int]?
        private var after: [Int]?
        var transitioning = false
        var pendingUpdate = false

        init(_ parent: CurlPager) { self.parent = parent }

        func isNext(_ pages: [Int]) -> Bool { after == pages }
        func isPrevious(_ pages: [Int]) -> Bool { before == pages }

        /// The finger curls (one finger navigates); the Pencil only under Mano; nothing while «Anotar con el dedo» lets
        /// the finger annotate with another tool.
        func configureGestures(_ pvc: UIPageViewController) {
            let reader = parent.reader
            let hand = reader.effectiveTool == .hand
            var types: [UITouch.TouchType] = []
            let fingerNavigates = !PadSettings.fingerAnnotates || hand
            if fingerNavigates && PadTestHooks.touchKind != .pencil { types.append(.direct) }
            if hand { types.append(.pencil); if PadTestHooks.touchKind == .pencil { types.append(.direct) } }
            let enabled = reader.zoom <= 1.01
            for g in pvc.gestureRecognizers where !(g is UITapGestureRecognizer) {
                g.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
                g.isEnabled = enabled && !types.isEmpty
            }
        }

        func host(_ pages: [Int]) -> PageHost {
            let root = AnyView(parent.content(pages)
                .frame(width: parent.size.width, height: parent.size.height)
                .background(Theme.ground)
                .environmentObject(parent.reader.app)
                .environment(\.zoomViewportSize, parent.size))
            let h = PageHost(rootView: root)
            h.pages = pages
            h.view.backgroundColor = UIColor(Theme.ground)
            return h
        }

        func show(pages: [Int], in pvc: UIPageViewController, direction: UIPageViewController.NavigationDirection?) {
            shown = pages
            before = parent.reader.previousSpread
            after = parent.reader.nextSpread
            let h = host(pages)
            if let direction {
                transitioning = true
                pvc.setViewControllers([h], direction: direction, animated: true) { [weak self, weak pvc] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.transitioning = false
                        if self.pendingUpdate, let pvc {
                            self.pendingUpdate = false
                            self.show(pages: self.parent.reader.visiblePages, in: pvc, direction: nil)
                        }
                    }
                }
            } else {
                pvc.setViewControllers([h], direction: .forward, animated: false)
            }
        }

        nonisolated func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
            MainActor.assumeIsolated {
                guard let h = vc as? PageHost, h.pages == shown, let p = before else { return nil }
                return host(p)
            }
        }

        nonisolated func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
            MainActor.assumeIsolated {
                guard let h = vc as? PageHost, h.pages == shown, let p = after else { return nil }
                return host(p)
            }
        }

        nonisolated func pageViewController(_ pvc: UIPageViewController, willTransitionTo pending: [UIViewController]) {
            MainActor.assumeIsolated { transitioning = true }
        }

        nonisolated func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            MainActor.assumeIsolated {
                transitioning = false
                guard completed, let h = pvc.viewControllers?.first as? PageHost else { return }
                let dir = (h.pages.first ?? 0) > (shown.first ?? 0) ? 1 : -1
                shown = h.pages
                parent.reader.performTurn(dir)
                before = parent.reader.previousSpread
                after = parent.reader.nextSpread
            }
        }
    }

    final class PageHost: UIHostingController<AnyView> {
        var pages: [Int] = []
    }
}
#endif
