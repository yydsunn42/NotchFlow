import AppKit
import Combine
import SwiftUI

enum AlertTint: Equatable {
    case green
    case amber
    case red
    case blue

    var color: Color {
        switch self {
        case .green: return Color(red: 0.25, green: 0.87, blue: 0.56)
        case .amber: return Color(red: 1.0, green: 0.72, blue: 0.22)
        case .red: return Color(red: 0.96, green: 0.34, blue: 0.34)
        case .blue: return Color(red: 0.36, green: 0.72, blue: 1.0)
        }
    }
}

struct NotchAlert: Equatable {
    let icon: String
    let agentKind: AgentKind?
    let sessionId: String?
    let title: String
    let detail: String
    let tint: AlertTint
}

enum NotchTab: String, CaseIterable, Identifiable {
    case music
    case mixer
    case performance
    case clipboard
    case agent
    case pomodoro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .music: return "音乐"
        case .mixer: return "音量"
        case .performance: return "性能"
        case .clipboard: return "剪贴"
        case .agent: return "AI"
        case .pomodoro: return "专注"
        }
    }

    var systemImage: String {
        switch self {
        case .music: return "music.note"
        case .mixer: return "slider.horizontal.3"
        case .performance: return "gauge.with.dots.needle.33percent"
        case .clipboard: return "doc.on.clipboard"
        case .agent: return "sparkles"
        case .pomodoro: return "timer"
        }
    }
}

/// Coordinates the shared state and lifecycle across all NotchFlow services and UI panels.
@MainActor
final class AppState: ObservableObject {
    @Published var isExpanded: Bool = false {
        didSet {
            if oldValue != isExpanded {
                syncPollingState()
            }
        }
    }
    @Published var isPinned: Bool = false
    @Published var activeTab: NotchTab = .music {
        didSet {
            if oldValue != activeTab {
                syncPollingState()
            }
        }
    }
    @Published private(set) var preferredScreenID = UserDefaults.standard.string(forKey: "preferredScreenID")
    @Published var isHoveringNotch: Bool = false
    @Published private(set) var activeAlert: NotchAlert?

    let mediaService = MediaService()
    let systemMonitor = SystemMonitorService()
    let keepAwake = KeepAwakeService()
    let pomodoro = PomodoroService()
    let screenRecord = ScreenRecordService()
    let clipboard = ClipboardService()
    let systemHUD = SystemHUDService()
    let agentMonitor = AgentMonitorService()
    let audioMixer = PerAppAudioMixerService()

    private var cancellables = Set<AnyCancellable>()
    private var alertDismissTask: Task<Void, Never>?
    private var alertQueue: [NotchAlert] = []

    var compactLeftWingWidth: CGFloat {
        let base: CGFloat = {
            if agentMonitor.hasRunningAgent || agentMonitor.hasWaitingAgent { return 38 }
            if pomodoro.isRunning || pomodoro.hasRemainingLessThanTotal { return 38 }
            if mediaService.hasActiveTrack { return 38 }
            if keepAwake.isActive { return 32 }
            return 0
        }()
        if activeAlert != nil {
            return max(base, 38)
        }
        return base
    }

    var compactRightWingWidth: CGFloat {
        let awakeExtra: CGFloat = keepAwake.isActive ? 18 : 0
        let musicWaveExtra: CGFloat = mediaService.hasActiveTrack ? 16 : 0
        let pomoActive = pomodoro.isRunning || pomodoro.hasRemainingLessThanTotal
        let pomoExtra: CGFloat = pomoActive ? 42 : 0

        let base: CGFloat = {
            if agentMonitor.hasRunningAgent || agentMonitor.hasWaitingAgent {
                return 52 + awakeExtra + musicWaveExtra + pomoExtra
            }
            if pomoActive {
                return 54 + awakeExtra + musicWaveExtra
            }
            if mediaService.hasActiveTrack {
                return 42 + awakeExtra
            }
            if keepAwake.isActive {
                return 28
            }
            return 0
        }()
        if activeAlert != nil {
            return max(base, 114)
        }
        return base
    }

    init() {
        wireAlerts()
        forwardServiceUpdates()
        syncPollingState()
    }

    func toggleExpanded() {
        if isExpanded {
            isPinned = false
            isExpanded = false
        } else {
            isExpanded = true
        }
    }

    func togglePinned() {
        isPinned.toggle()
        if isPinned {
            isExpanded = true
        }
    }

    func selectTab(_ tab: NotchTab) {
        activeTab = tab
        if !isExpanded {
            isExpanded = true
        }
    }

    func stepTab(by delta: Int) {
        let tabs = NotchTab.allCases
        guard let currentIndex = tabs.firstIndex(of: activeTab) else { return }
        let nextIndex = (currentIndex + delta + tabs.count) % tabs.count
        activeTab = tabs[nextIndex]
    }

    func triggerScreenRecord() {
        isPinned = false
        isExpanded = false
        screenRecord.launchSystemRecorder()
    }

    func cycleScreen() {
        let screens = NSScreen.screens
        guard let current = NotchGeometry.resolveScreen(preferredScreenID),
              let index = screens.firstIndex(of: current),
              let id = NotchGeometry.identifier(for: screens[(index + 1) % screens.count]) else { return }
        preferredScreenID = id
        UserDefaults.standard.set(id, forKey: "preferredScreenID")
    }

    func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    func showAlert(_ alert: NotchAlert) {
        let duration: TimeInterval = alert.tint == .amber ? 6.5 : 5.0
        if let current = activeAlert {
            if alert == current {
                scheduleAlertDismiss(after: duration)
                return
            }
            if alert.tint == .amber && current.tint != .amber {
                presentAlertNow(alert, duration: duration)
                return
            }
            if !alertQueue.contains(alert) && alertQueue.count < 4 {
                alertQueue.append(alert)
            }
            return
        }
        presentAlertNow(alert, duration: duration)
    }

    func dismissCurrentAlert() {
        alertDismissTask?.cancel()
        if !alertQueue.isEmpty {
            let next = alertQueue.removeFirst()
            presentAlertNow(next, duration: next.tint == .amber ? 6.5 : 5.0)
        } else {
            activeAlert = nil
        }
    }

    func handleAlertTap(_ alert: NotchAlert) {
        dismissCurrentAlert()
        if let kind = alert.agentKind {
            let targetSession: AgentSession? = {
                if let sid = alert.sessionId,
                   let match = agentMonitor.sessions.first(where: { $0.id == sid })
                {
                    return match
                }
                return agentMonitor.sessions.first(where: { $0.kind == kind && $0.status == .waiting })
                    ?? agentMonitor.sessions.first(where: { $0.kind == kind && $0.status == .running })
                    ?? agentMonitor.sessions.first(where: { $0.kind == kind })
            }()

            if let session = targetSession {
                agentMonitor.activateAgentApp(session)
            } else {
                selectTab(.agent)
            }
        } else {
            selectTab(.pomodoro)
        }
    }

    private func presentAlertNow(_ alert: NotchAlert, duration: TimeInterval) {
        activeAlert = alert
        scheduleAlertDismiss(after: duration)
    }

    private func scheduleAlertDismiss(after duration: TimeInterval) {
        alertDismissTask?.cancel()
        let nanos = UInt64(duration * 1_000_000_000)
        alertDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            if !self.alertQueue.isEmpty {
                let next = self.alertQueue.removeFirst()
                self.presentAlertNow(next, duration: next.tint == .amber ? 6.5 : 5.0)
            } else {
                self.activeAlert = nil
            }
        }
    }

    func shutdownAll() {
        alertDismissTask?.cancel()
        alertQueue.removeAll()
        keepAwake.deactivate()
        mediaService.stop()
        systemMonitor.stopPolling()
        clipboard.stop()
        systemHUD.stop()
        agentMonitor.stop()
        audioMixer.teardownAllTaps()
    }

    private func wireAlerts() {
        agentMonitor.debugMediaProvider = { [weak self] in
            var dict = self?.mediaService.debugSnapshot() ?? [:]
            dict["hudEventTapActive"] = self?.systemHUD.isEventTapActive ?? false
            return dict
        }

        agentMonitor.onStatusAlert = { [weak self] session in
            let taskTitle = session.alertTitle
            switch session.status {
            case .done:
                self?.showAlert(NotchAlert(
                    icon: "checkmark.circle.fill",
                    agentKind: session.kind,
                    sessionId: session.id,
                    title: taskTitle,
                    detail: "已完成",
                    tint: .green
                ))
            case .waiting:
                self?.showAlert(NotchAlert(
                    icon: "bell.badge.fill",
                    agentKind: session.kind,
                    sessionId: session.id,
                    title: session.waitingReason ?? taskTitle,
                    detail: session.isAuthPrompt ? "需要授权" : "待确认",
                    tint: .amber
                ))
            case .error:
                self?.showAlert(NotchAlert(
                    icon: "exclamationmark.triangle.fill",
                    agentKind: session.kind,
                    sessionId: session.id,
                    title: taskTitle,
                    detail: "执行出错",
                    tint: .red
                ))
            case .running, .idle:
                break
            }
        }

        pomodoro.onSessionCompleted = { [weak self] mode in
            self?.showAlert(NotchAlert(
                icon: "checkmark.circle.fill",
                agentKind: nil,
                sessionId: nil,
                title: "番茄",
                detail: mode == .focus ? "专注完成" : "休息结束",
                tint: .green
            ))
        }
    }

    private func syncPollingState() {
        if isExpanded && activeTab == .performance {
            systemMonitor.startPolling()
        } else {
            systemMonitor.stopPolling()
        }

        mediaService.isMusicPanelVisible = (isExpanded && activeTab == .music)
        audioMixer.setPanelVisible(isExpanded && activeTab == .mixer)
        systemHUD.isMixerVisible = isExpanded && activeTab == .mixer
    }

    private func forwardServiceUpdates() {
        let publishers: [ObservableObjectPublisher] = [
            mediaService.objectWillChange,
            keepAwake.objectWillChange,
            pomodoro.objectWillChange,
            systemHUD.objectWillChange,
            agentMonitor.objectWillChange
        ]
        for pub in publishers {
            pub.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        }

        agentMonitor.$sessions
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !self.agentMonitor.hasWaitingAgent {
                        self.alertQueue.removeAll { $0.tint == .amber }
                        if self.activeAlert?.tint == .amber {
                            self.dismissCurrentAlert()
                        }
                    }
                }
            }
            .store(in: &cancellables)
    }
}
