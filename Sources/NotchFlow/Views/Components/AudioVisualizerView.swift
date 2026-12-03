import SwiftUI

/// Compact equalizer tinted by the album artwork accent color.
struct AudioVisualizerView: View {
    let isPlaying: Bool
    let accentColor: Color
    var barCount: Int = 6
    var maxHeight: CGFloat = 14
    var barWidth: CGFloat = 2.4
    var spacing: CGFloat = 2.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        EqualizerBars(animated: isPlaying && !reduceMotion, accent: accentColor,
                      count: barCount, height: maxHeight, width: barWidth, spacing: spacing)
            .frame(width: CGFloat(barCount) * barWidth + CGFloat(max(0, barCount - 1)) * spacing,
                   height: maxHeight)
    }
}

private struct EqualizerBars: NSViewRepresentable, Equatable {
    let animated: Bool
    let accent: Color
    let count: Int
    let height: CGFloat
    let width: CGFloat
    let spacing: CGFloat

    final class BarView: NSView {
        var configuration: EqualizerBars?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let rootLayer = CALayer()
            self.layer = rootLayer
            self.wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> BarView {
        BarView()
    }

    func updateNSView(_ view: BarView, context: Context) {
        guard view.configuration != self, let root = view.layer else { return }
        let previous = view.configuration
        view.configuration = self
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if root.sublayers?.count != count {
            root.sublayers = (0..<count).map { _ in CALayer() }
        }
        let idleHeights: [CGFloat] = [4, 7, 5, 8, 5, 4]
        let phases = [0.4, 1.5, 2.7, 0.9, 2.1, 3.2]
        let frameRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
        for (index, bar) in (root.sublayers ?? []).enumerated() {
            let alpha = 0.95 - CGFloat(index) / CGFloat(max(1, count - 1)) * 0.25
            bar.backgroundColor = NSColor(accent).withAlphaComponent(alpha).cgColor
            bar.cornerRadius = width / 2
            bar.bounds.size = CGSize(width: width, height: min(height, idleHeights[index % idleHeights.count]))
            bar.position = CGPoint(x: width / 2 + CGFloat(index) * (width + spacing), y: height / 2)
            if animated {
                if previous?.height == height, bar.animation(forKey: "level") != nil { continue }
                let level = CABasicAnimation(keyPath: "bounds.size.height")
                level.fromValue = min(3.5, height)
                level.toValue = height
                let speed = 5.4 + Double(index % 3) * 1.15
                level.duration = Double.pi / speed
                level.timeOffset = phases[index % phases.count] / speed
                level.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                level.autoreverses = true
                level.repeatCount = .infinity
                level.preferredFrameRateRange = frameRate
                bar.add(level, forKey: "level")
            } else {
                bar.removeAnimation(forKey: "level")
            }
        }
    }
}
