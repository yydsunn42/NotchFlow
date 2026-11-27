import SwiftUI

/// Compact animated 6-bar equalizer tinted by album artwork accent color.
struct AudioVisualizerView: View {
    let isPlaying: Bool
    let accentColor: Color
    var barCount: Int = 6
    var maxHeight: CGFloat = 14
    var barWidth: CGFloat = 2.4
    var spacing: CGFloat = 2.0

    private let basePhases: [Double] = [0.4, 1.5, 2.7, 0.9, 2.1, 3.2]

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.14, paused: !isPlaying)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<barCount, id: \.self) { index in
                    let h = barHeight(for: index, time: t)
                    Capsule(style: .continuous)
                        .fill(barColor(for: index))
                        .frame(width: barWidth, height: h)
                }
            }
            .frame(height: maxHeight)
        }
    }

    private func barHeight(for index: Int, time: TimeInterval) -> CGFloat {
        guard isPlaying else {
            let idleHeights: [CGFloat] = [4, 7, 5, 8, 5, 4]
            return min(maxHeight, idleHeights[index % idleHeights.count])
        }
        let phase = basePhases[index % basePhases.count]
        let speed = 5.4 + Double(index % 3) * 1.15
        let wave = 0.5 + 0.5 * sin(time * speed + phase)
        let minH: CGFloat = 3.5
        return minH + CGFloat(wave) * (maxHeight - minH)
    }

    private func barColor(for index: Int) -> Color {
        let ratio = Double(index) / Double(max(barCount - 1, 1))
        return accentColor.opacity(0.95 - ratio * 0.25)
    }
}
