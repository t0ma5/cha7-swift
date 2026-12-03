// The double checkmark: the web draws it as one icon (FontAwesome's
// `check-double`), and two separate ticks look like two ticks — which is
// exactly what the app showed before this shape existed.
//
// Two strokes that overlap: the first one smaller and lower, the second one
// bigger and to the right, drawn with the same round pen. The shape returns
// the path; the view that uses it strokes it.

import SwiftUI

struct DoubleCheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()

        // The first check: small, low, on the left.
        path.move(to: CGPoint(x: w * 0.02, y: h * 0.52))
        path.addLine(to: CGPoint(x: w * 0.20, y: h * 0.74))
        path.addLine(to: CGPoint(x: w * 0.46, y: h * 0.26))

        // The second: bigger, on the right, overlapping the first.
        path.move(to: CGPoint(x: w * 0.28, y: h * 0.58))
        path.addLine(to: CGPoint(x: w * 0.48, y: h * 0.86))
        path.addLine(to: CGPoint(x: w * 0.98, y: h * 0.12))

        return path
    }

    /// The pen the strokes are drawn with: the same proportion whatever the
    /// size the view asks for.
    static func pen(for height: CGFloat) -> CGFloat {
        max(1, height * 0.15)
    }
}
