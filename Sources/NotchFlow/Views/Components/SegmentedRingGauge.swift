import SwiftUI

/// 24-tick radial segmented gauge ring matching the dark performance dashboard style.
struct SegmentedRingGauge: View {
    let progress: Double
    let color: Color
    let systemImage: String?
    let centerText: String?
    var segmentCount: Int = 24
    var size: CGFloat = 46
    var tickLength: CGFloat = 6.5
    var tickWidth: CGFloat = 2.0

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        let litCount = clamped > 0 ? max(1, Int(round(clamped * Double(segmentCount)))) : 0

        ZStack {
            ForEach(0..<segmentCount, id: \.self) { index in
                let angle = Double(index) / Double(segmentCount) * 360.0
                let isLit = index < litCount
                Capsule(style: .continuous)
                    .fill(isLit ? color : Color.white.opacity(0.14))
                    .frame(width: tickWidth, height: tickLength)
                    .offset(y: -(size / 2 - tickLength / 2))
                    .rotationEffect(.degrees(angle))
            }

            VStack(spacing: 1) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size * 0.21, weight: .semibold))
                        .foregroundStyle(color)
                }
                if let centerText, !centerText.isEmpty {
                    Text(centerText)
                        .font(.system(size: size * 0.18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .monospacedDigit()
                }
            }
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.35), value: litCount)
    }
}
