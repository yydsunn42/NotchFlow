import SwiftUI

struct PomodoroPanelView: View {
    @ObservedObject var pomodoro: PomodoroService

    private var accentColor: Color {
        switch pomodoro.mode {
        case .focus:
            return Color(red: 1.0, green: 0.48, blue: 0.28)
        case .shortBreak:
            return Color(red: 0.25, green: 0.87, blue: 0.56)
        case .longBreak:
            return Color(red: 0.26, green: 0.78, blue: 0.95)
        }
    }

    private var modeSymbol: String {
        switch pomodoro.mode {
        case .focus: return "flame.fill"
        case .shortBreak: return "leaf.fill"
        case .longBreak: return "moon.stars.fill"
        }
    }

    private var configuredMinutes: Int {
        max(1, Int(round(pomodoro.totalSeconds / 60)))
    }

    var body: some View {
        HStack(spacing: 18) {
            // Left centerpiece: glowing focus ring
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [accentColor.opacity(0.18), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 54
                        )
                    )
                    .frame(width: 106, height: 106)

                SegmentedRingGauge(
                    progress: pomodoro.isRunning || pomodoro.hasRemainingLessThanTotal
                        ? pomodoro.remainingFraction
                        : 1.0,
                    color: accentColor,
                    systemImage: nil,
                    centerText: nil,
                    segmentCount: 28,
                    size: 100,
                    tickLength: 8.0,
                    tickWidth: 2.3
                )

                VStack(spacing: 2) {
                    Image(systemName: modeSymbol)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(accentColor)

                    Text(pomodoro.formattedRemaining)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)

                    Text(pomodoro.justCompleted ? "已完成!" : pomodoro.mode.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }

            // Right column: balanced 3-row layout aligned top-to-bottom with the ring
            VStack(spacing: 10) {
                // Row 1: Full-width equal segmented mode picker
                HStack(spacing: 3) {
                    ForEach(PomodoroMode.allCases) { mode in
                        let selected = pomodoro.mode == mode
                        Button {
                            pomodoro.selectMode(mode)
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(selected ? .black : .white.opacity(0.75))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5.5)
                                .background(
                                    selected ? accentColor : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.08), in: Capsule())

                // Row 2: Wide primary action button + circular reset
                HStack(spacing: 8) {
                    Button {
                        pomodoro.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: pomodoro.isRunning ? "pause.fill" : "play.fill")
                                .font(.system(size: 11.5, weight: .bold))
                            Text(pomodoro.isRunning ? "暂停计时" : "开始专注")
                                .font(.system(size: 12.5, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        pomodoro.reset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("重置计时")
                }

                // Row 3: Compact duration stepper capsule + completed rounds pill
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        Button {
                            pomodoro.adjustMinutes(by: -5)
                        } label: {
                            Text("-5")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(pomodoro.isRunning ? 0.3 : 0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                        }
                        .buttonStyle(.plain)
                        .disabled(pomodoro.isRunning)

                        Text("\(configuredMinutes)m")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 4)

                        Button {
                            pomodoro.adjustMinutes(by: 5)
                        } label: {
                            Text("+5")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(pomodoro.isRunning ? 0.3 : 0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                        }
                        .buttonStyle(.plain)
                        .disabled(pomodoro.isRunning)
                    }
                    .background(Color.white.opacity(0.08), in: Capsule())

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                        Text("已完成 \(pomodoro.completedCount) 轮")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}
