import SwiftUI

struct OpenAILogoView: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            ForEach(0..<6, id: \.self) { i in
                Capsule()
                    .stroke(Color.white, lineWidth: max(1.1, size * 0.095))
                    .frame(width: size * 0.34, height: size * 0.62)
                    .offset(x: size * 0.14, y: -size * 0.14)
                    .rotationEffect(.degrees(Double(i) * 60))
            }
        }
        .frame(width: size, height: size)
    }
}

struct GeminiStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let cx = rect.midX
        let cy = rect.midY
        var p = Path()
        p.move(to: CGPoint(x: cx, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: cy), control: CGPoint(x: cx + w * 0.08, y: cy - h * 0.08))
        p.addQuadCurve(to: CGPoint(x: cx, y: rect.maxY), control: CGPoint(x: cx + w * 0.08, y: cy + h * 0.08))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: cy), control: CGPoint(x: cx - w * 0.08, y: cy + h * 0.08))
        p.addQuadCurve(to: CGPoint(x: cx, y: rect.minY), control: CGPoint(x: cx - w * 0.08, y: cy - h * 0.08))
        p.closeSubpath()
        return p
    }
}

struct AntigravityArchShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + w * 0.14, y: rect.maxY - h * 0.10))
        p.addCurve(
            to: CGPoint(x: rect.midX, y: rect.minY + h * 0.12),
            control1: CGPoint(x: rect.minX + w * 0.28, y: rect.minY + h * 0.38),
            control2: CGPoint(x: rect.midX - w * 0.14, y: rect.minY + h * 0.12)
        )
        p.addCurve(
            to: CGPoint(x: rect.maxX - w * 0.14, y: rect.maxY - h * 0.10),
            control1: CGPoint(x: rect.midX + w * 0.14, y: rect.minY + h * 0.12),
            control2: CGPoint(x: rect.maxX - w * 0.28, y: rect.minY + h * 0.38)
        )
        return p
    }
}

struct ClaudeSunburstView: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            ForEach(0..<12, id: \.self) { i in
                Capsule()
                    .fill(Color(red: 0.87, green: 0.49, blue: 0.35))
                    .frame(width: max(1.2, size * 0.11), height: size * 0.46)
                    .offset(y: -size * 0.26)
                    .rotationEffect(.degrees(Double(i) * 30))
            }
            Circle()
                .fill(Color(red: 0.87, green: 0.49, blue: 0.35))
                .frame(width: size * 0.26, height: size * 0.26)
        }
        .frame(width: size, height: size)
    }
}

struct AgentBrandGlyph: View {
    let kind: AgentKind
    let size: CGFloat

    var body: some View {
        switch kind {
        case .codex:
            OpenAILogoView(size: size)
        case .antigravity:
            AntigravityArchShape()
                .stroke(
                    LinearGradient(
                        colors: [
                            Color(red: 0.26, green: 0.52, blue: 0.96),
                            Color(red: 0.20, green: 0.66, blue: 0.33),
                            Color(red: 0.98, green: 0.74, blue: 0.02),
                            Color(red: 0.92, green: 0.26, blue: 0.21)
                        ],
                        startPoint: .bottomLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: StrokeStyle(lineWidth: max(2.0, size * 0.22), lineCap: .round, lineJoin: .round)
                )
                .frame(width: size, height: size)
        case .claude:
            ClaudeSunburstView(size: size)
        case .gemini:
            GeminiStarShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.30, green: 0.56, blue: 1.0),
                            Color(red: 0.58, green: 0.42, blue: 0.98),
                            Color(red: 0.85, green: 0.40, blue: 0.62)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
        case .custom:
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.82, weight: .semibold))
                .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0))
        }
    }
}

/// Circular Agent badge with an animated rotating orbital ring & pulse halo while working.
struct WorkingAgentBadgeView: View {
    let kind: AgentKind
    let status: AgentStatus
    let size: CGFloat

    private var isAnimated: Bool {
        status == .running || status == .waiting
    }

    private var ringColors: [Color] {
        switch status {
        case .waiting:
            return [Color.orange, Color.yellow.opacity(0.85), Color.orange.opacity(0.25), Color.orange]
        case .done:
            return [Color(red: 0.25, green: 0.87, blue: 0.56), Color(red: 0.25, green: 0.87, blue: 0.56)]
        case .error:
            return [Color.red, Color.red.opacity(0.5)]
        case .idle:
            return [Color.white.opacity(0.3), Color.white.opacity(0.3)]
        case .running:
            switch kind {
            case .antigravity:
                return [
                    Color(red: 0.26, green: 0.52, blue: 0.96),
                    Color(red: 0.20, green: 0.76, blue: 0.43),
                    Color(red: 0.98, green: 0.74, blue: 0.02),
                    Color(red: 0.92, green: 0.26, blue: 0.21),
                    Color(red: 0.26, green: 0.52, blue: 0.96)
                ]
            case .codex:
                return [
                    Color.white,
                    Color(red: 0.36, green: 0.78, blue: 1.0),
                    Color.white.opacity(0.18),
                    Color.white
                ]
            case .claude:
                return [
                    Color(red: 0.92, green: 0.52, blue: 0.36),
                    Color(red: 1.0, green: 0.74, blue: 0.52),
                    Color(red: 0.92, green: 0.52, blue: 0.36).opacity(0.2),
                    Color(red: 0.92, green: 0.52, blue: 0.36)
                ]
            case .gemini, .custom:
                return [
                    Color(red: 0.36, green: 0.65, blue: 1.0),
                    Color(red: 0.72, green: 0.42, blue: 0.98),
                    Color(red: 0.36, green: 0.65, blue: 1.0).opacity(0.2),
                    Color(red: 0.36, green: 0.65, blue: 1.0)
                ]
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.08)).frame(width: size, height: size)
            AgentRing(colors: ringColors, animated: isAnimated && !reduceMotion)
            AgentBrandGlyph(kind: kind, size: size * 0.58)
        }
        .frame(width: size + 4, height: size + 4)
    }
}

/// Core Animation rotates the gradient independently of SwiftUI layout.
private struct AgentRing: NSViewRepresentable {
    let colors: [Color]
    let animated: Bool

    func makeNSView(context: Context) -> RingView { RingView() }

    func updateNSView(_ view: RingView, context: Context) {
        view.configure(colors: colors, animated: animated)
    }

    final class RingView: NSView {
        private let gradient = CAGradientLayer()
        private let maskRing = CAShapeLayer()
        private let halo = CAShapeLayer()
        private var palette: [Color] = []

        init() {
            super.init(frame: .zero)
            let rootLayer = CALayer()
            self.layer = rootLayer
            self.wantsLayer = true
            gradient.type = .conic
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            maskRing.fillColor = nil
            maskRing.strokeColor = NSColor.white.cgColor
            gradient.mask = maskRing
            halo.fillColor = nil
            halo.lineWidth = 1.5
            rootLayer.addSublayer(halo)
            rootLayer.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            maskRing.frame = gradient.bounds
            halo.frame = bounds
            let width = max(1.6, (bounds.width - 4) * 0.085)
            maskRing.lineWidth = width
            maskRing.path = CGPath(ellipseIn: gradient.bounds.insetBy(dx: 2 + width / 2, dy: 2 + width / 2), transform: nil)
            halo.path = CGPath(ellipseIn: bounds.insetBy(dx: 0.8, dy: 0.8), transform: nil)
            CATransaction.commit()
        }

        func configure(colors: [Color], animated: Bool) {
            if colors != palette {
                palette = colors
                gradient.colors = colors.map { NSColor($0).cgColor }
                halo.strokeColor = colors.first.map { NSColor($0).cgColor }
            }
            halo.isHidden = !animated
            guard animated != (gradient.animation(forKey: "rotation") != nil) else { return }
            if animated {
                let frameRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = Double.pi * 2
                spin.duration = 360 / 165.0
                spin.repeatCount = .infinity
                spin.preferredFrameRateRange = frameRate
                gradient.add(spin, forKey: "rotation")
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.18
                pulse.toValue = 0.42
                pulse.duration = 0.75
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.preferredFrameRateRange = frameRate
                halo.add(pulse, forKey: "pulse")
            } else {
                gradient.removeAnimation(forKey: "rotation")
                halo.removeAnimation(forKey: "pulse")
            }
        }
    }
}

/// Circular compact badge for Pomodoro / Focus mode showing a live progress arc and mode glyph.
struct FocusOrbBadgeView: View {
    let progress: Double
    let color: Color
    let mode: PomodoroMode
    let size: CGFloat

    private var symbolName: String {
        switch mode {
        case .focus: return "flame.fill"
        case .shortBreak: return "leaf.fill"
        case .longBreak: return "moon.stars.fill"
        }
    }

    var body: some View {
        let clamped = min(max(progress, 0.03), 1.0)
        ZStack {
            Circle()
                .fill(color.opacity(0.14))
                .frame(width: size, height: size)

            Circle()
                .stroke(Color.white.opacity(0.15), lineWidth: max(1.8, size * 0.1))
                .frame(width: size, height: size)

            Circle()
                .trim(from: 0, to: clamped)
                .stroke(color, style: StrokeStyle(lineWidth: max(1.8, size * 0.1), lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: size, height: size)

            Image(systemName: symbolName)
                .font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}
