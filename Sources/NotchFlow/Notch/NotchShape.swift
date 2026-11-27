import SwiftUI

/// Black notch silhouette with concave top shoulders flush against the screen top edge
/// and smooth rounded bottom corners.
struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = NotchBorderShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        ).path(in: rect)
        path.closeSubpath()
        return path
    }
}

/// Open border path tracing left, bottom, and right edges only (no top edge stroke),
/// so the notch top merges seamlessly with the hardware screen bezel.
struct NotchBorderShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let tr = min(topCornerRadius, rect.width / 4, rect.height / 3)
        let br = min(bottomCornerRadius, (rect.width - 2 * tr) / 2, rect.height - tr)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY + tr),
            control: CGPoint(x: rect.minX + tr, y: rect.minY)
        )

        path.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))

        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + tr, y: rect.maxY)
        )

        path.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))

        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - tr, y: rect.maxY)
        )

        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))

        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - tr, y: rect.minY)
        )

        return path
    }
}
