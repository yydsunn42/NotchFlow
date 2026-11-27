import SwiftUI

/// Sleek, always-vibrant slider tailored for non-activating dark NSPanel overlays.
/// Shows full track limits clearly and uses a compact 10pt circular thumb.
struct NotchSliderView: View {
    let value: Double
    let range: ClosedRange<Double>
    let accentColor: Color
    var referenceMark: Double? = nil
    let onChange: (Double) -> Void

    private var span: Double {
        max(range.upperBound - range.lowerBound, 0.0001)
    }

    private var fraction: Double {
        min(max((value - range.lowerBound) / span, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let thumbSize: CGFloat = 10
            let fillWidth = max(4, width * fraction)
            let thumbX = min(max(width * fraction - thumbSize / 2, 0), width - thumbSize)

            ZStack(alignment: .leading) {
                // Full track showing clear upper limit
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.20))
                    .frame(height: 5)

                // Optional reference tick (e.g. 100% baseline on 0...150% mixer)
                if let ref = referenceMark, ref > range.lowerBound, ref < range.upperBound {
                    let refFrac = (ref - range.lowerBound) / span
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 1.5, height: 9)
                        .offset(x: width * refFrac - 0.75)
                }

                // Active colored fill bar
                Capsule(style: .continuous)
                    .fill(accentColor)
                    .frame(width: fillWidth, height: 5)

                // Compact circular thumb
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .stroke(accentColor, lineWidth: 1.5)
                    )
                    .offset(x: thumbX)
            }
            .frame(height: 16)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let frac = min(max(gesture.location.x / width, 0), 1)
                        let newVal = range.lowerBound + frac * span
                        onChange(newVal)
                    }
            )
        }
        .frame(height: 16)
    }
}
