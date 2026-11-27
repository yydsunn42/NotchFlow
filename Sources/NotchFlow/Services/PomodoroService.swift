import AppKit
import Foundation

enum PomodoroMode: String, CaseIterable, Identifiable {
    case focus
    case shortBreak
    case longBreak

    var id: String { rawValue }

    var title: String {
        switch self {
        case .focus: return "专注"
        case .shortBreak: return "短休"
        case .longBreak: return "长休"
        }
    }

    var defaultMinutes: Int {
        switch self {
        case .focus: return 25
        case .shortBreak: return 5
        case .longBreak: return 15
        }
    }
}

/// Drift-free Pomodoro focus timer using wall-clock target dates.
@MainActor
final class PomodoroService: ObservableObject {
    @Published private(set) var mode: PomodoroMode = .focus
    @Published private(set) var totalSeconds: TimeInterval = 25 * 60
    @Published private(set) var remainingSeconds: TimeInterval = 25 * 60
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var completedCount: Int = 0
    @Published private(set) var justCompleted: Bool = false

    var onSessionCompleted: ((PomodoroMode) -> Void)?

    private var targetEndDate: Date?
    private var tickTimer: Timer?

    var hasRemainingLessThanTotal: Bool {
        remainingSeconds < totalSeconds - 0.5
    }

    var progress: Double {
        guard totalSeconds > 0 else { return 0 }
        let elapsed = totalSeconds - remainingSeconds
        return min(max(elapsed / totalSeconds, 0), 1)
    }

    var remainingFraction: Double {
        guard totalSeconds > 0 else { return 1 }
        return min(max(remainingSeconds / totalSeconds, 0), 1)
    }

    var formattedRemaining: String {
        let total = max(0, Int(ceil(remainingSeconds)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    func selectMode(_ newMode: PomodoroMode) {
        pause()
        justCompleted = false
        mode = newMode
        let seconds = TimeInterval(newMode.defaultMinutes * 60)
        totalSeconds = seconds
        remainingSeconds = seconds
    }

    func adjustMinutes(by delta: Int) {
        guard !isRunning else { return }
        justCompleted = false
        let currentMins = max(1, Int(round(totalSeconds / 60)))
        let updatedMins = min(max(currentMins + delta, 1), 90)
        let seconds = TimeInterval(updatedMins * 60)
        totalSeconds = seconds
        remainingSeconds = seconds
    }

    func toggle() {
        if isRunning {
            pause()
        } else {
            start()
        }
    }

    func start() {
        guard !isRunning else { return }
        if remainingSeconds <= 0 {
            remainingSeconds = totalSeconds
        }
        justCompleted = false
        targetEndDate = Date().addingTimeInterval(remainingSeconds)
        isRunning = true

        tickTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    func pause() {
        if let targetEndDate, isRunning {
            remainingSeconds = max(0, targetEndDate.timeIntervalSinceNow)
        }
        isRunning = false
        targetEndDate = nil
        tickTimer?.invalidate()
        tickTimer = nil
    }

    func reset() {
        pause()
        justCompleted = false
        remainingSeconds = totalSeconds
    }

    private func tick() {
        guard isRunning, let targetEndDate else { return }
        let left = targetEndDate.timeIntervalSinceNow
        if left <= 0 {
            remainingSeconds = 0
            finishSession()
        } else if Int(ceil(left)) != Int(ceil(remainingSeconds)) {
            remainingSeconds = left
        }
    }

    private func finishSession() {
        pause()
        if mode == .focus {
            completedCount += 1
        }
        justCompleted = true
        if let sound = NSSound(named: NSSound.Name("Hero")) {
            sound.volume = 0.48
            sound.play()
        }
        onSessionCompleted?(mode)
        remainingSeconds = totalSeconds

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self?.justCompleted = false
        }
    }
}
