import SwiftUI

/// The dotted background at the current viewport. It reads the viewport itself, so the canvas view that
/// contains it is not re-evaluated by every pan / zoom step.
struct DotGridLayer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        DotGridBackground(viewport: app.canvas.viewport).equatable()
    }
}

/// Infinite dotted background that follows the viewport.
struct DotGridBackground: View, Equatable {
    let viewport: Viewport

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            var spacing = Theme.dotSpacing * viewport.scale
            // Keep the dot density readable when zoomed out.
            while spacing < 14 { spacing *= 2 }
            let radius = max(0.7, min(1.4, 1.2 * viewport.scale))
            let startX = viewport.offset.x.truncatingRemainder(dividingBy: spacing) - spacing
            let startY = viewport.offset.y.truncatingRemainder(dividingBy: spacing) - spacing
            var path = Path()
            var y = startY
            while y <= size.height + spacing {
                var x = startX
                while x <= size.width + spacing {
                    path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
            }
            context.fill(path, with: .color(Theme.canvasDot))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
