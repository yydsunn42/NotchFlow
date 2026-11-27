import SwiftUI

struct NotchRootView: View {
    @ObservedObject var appState: AppState
    let geometry: NotchGeometry

    private var leftWingWidth: CGFloat {
        appState.compactLeftWingWidth
    }

    private var rightWingWidth: CGFloat {
        appState.compactRightWingWidth
    }

    private var hasDropDownAlert: Bool {
        !appState.isExpanded && appState.activeAlert != nil
    }

    private var currentWidth: CGFloat {
        appState.isExpanded
            ? geometry.expandedSize.width
            : geometry.closedWidth(leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
    }

    private var currentOffsetX: CGFloat {
        appState.isExpanded ? 0 : geometry.closedCenterOffsetX(leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
    }

    private var currentHeight: CGFloat {
        if appState.isExpanded {
            return geometry.expandedSize.height
        }
        return geometry.closedHeight + (hasDropDownAlert ? geometry.alertExtraHeight : 0)
    }

    private var activeTopRadius: CGFloat {
        appState.isExpanded ? geometry.expandedTopCornerRadius : geometry.compactTopCornerRadius
    }

    private var activeBottomRadius: CGFloat {
        if appState.isExpanded { return 20 }
        return hasDropDownAlert ? 16 : 10
    }

    var body: some View {
        let shape = NotchShape(
            topCornerRadius: activeTopRadius,
            bottomCornerRadius: activeBottomRadius
        )

        ZStack(alignment: .top) {
            Color.clear
                .frame(width: geometry.panelSize.width, height: geometry.panelSize.height)

            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)

                if appState.isExpanded {
                    expandedContent
                        .padding(.horizontal, geometry.expandedTopCornerRadius + 2)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                } else {
                    compactStack
                        .padding(.horizontal, geometry.compactTopCornerRadius)
                        .transition(.opacity)
                }
            }
            .frame(width: currentWidth, height: currentHeight, alignment: .top)
            .clipShape(shape)
            .offset(x: currentOffsetX)
            .animation(.spring(response: 0.32, dampingFraction: 0.84), value: appState.isExpanded)
            .animation(.spring(response: 0.30, dampingFraction: 0.84), value: hasDropDownAlert)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: leftWingWidth)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: rightWingWidth)
        }
        .frame(width: geometry.panelSize.width, height: geometry.panelSize.height, alignment: .top)
    }

    // MARK: - Compact (Closed + Optional Drop-Down Alert)

    private var compactStack: some View {
        VStack(spacing: 0) {
            compactTopBar

            if let alert = appState.activeAlert {
                dropDownAlertBar(alert)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: leftWingWidth + geometry.notchWidth + rightWingWidth, alignment: .top)
    }

    private var compactTopBar: some View {
        HStack(spacing: 0) {
            leftCompactWing
                .frame(width: leftWingWidth, height: geometry.closedHeight)

            Spacer()
                .frame(width: geometry.notchWidth, height: geometry.closedHeight)

            rightCompactWing
                .frame(width: rightWingWidth, height: geometry.closedHeight)
        }
        .frame(width: leftWingWidth + geometry.notchWidth + rightWingWidth, height: geometry.closedHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.isExpanded = true
        }
    }

    private func dropDownAlertBar(_ alert: NotchAlert) -> some View {
        HStack(spacing: 7) {
            if let kind = alert.agentKind {
                AgentBrandGlyph(kind: kind, size: 15)
            } else {
                Image(systemName: alert.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(alert.tint.color)
            }

            Text(alert.title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)

            Text(alert.detail)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(alert.tint.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(alert.tint.color.opacity(0.16), in: Capsule())

            if alert.agentKind != nil {
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: geometry.alertExtraHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.handleAlertTap(alert)
        }
    }

    private var isPomodoroActive: Bool {
        appState.pomodoro.isRunning || appState.pomodoro.hasRemainingLessThanTotal
    }

    private var pomodoroAccentColor: Color {
        switch appState.pomodoro.mode {
        case .focus: return Color(red: 1.0, green: 0.48, blue: 0.28)
        case .shortBreak: return Color(red: 0.25, green: 0.87, blue: 0.56)
        case .longBreak: return Color(red: 0.26, green: 0.78, blue: 0.95)
        }
    }

    @ViewBuilder
    private var leftCompactWing: some View {
        if let hud = appState.systemHUD.activeHUD {
            HStack(spacing: 5) {
                Image(systemName: hudIconName(hud))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hudColor(hud))
                Text(hud.kind == .volume ? (hud.isMuted ? "静音" : "音量") : "亮度")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
        } else if let agent = activeRunningOrWaitingAgent {
            // Left wing: single Agent orb with clean outer/inner breathing room
            WorkingAgentBadgeView(kind: agent.kind, status: agent.status, size: 22)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.leading, 3)
                .contentShape(Rectangle())
                .onTapGesture {
                    appState.selectTab(.agent)
                }
        } else if isPomodoroActive {
            if let track = appState.mediaService.activePlayingTrack {
                compactSquareArtwork(track, size: 24)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.leading, 3)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.selectTab(.music)
                    }
            } else {
                FocusOrbBadgeView(
                    progress: appState.pomodoro.remainingFraction,
                    color: pomodoroAccentColor,
                    mode: appState.pomodoro.mode,
                    size: 22
                )
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.leading, 3)
                .contentShape(Rectangle())
                .onTapGesture {
                    appState.selectTab(.pomodoro)
                }
            }
        } else if let track = appState.mediaService.activePlayingTrack {
            compactSquareArtwork(track, size: 24)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.leading, 3)
        } else if appState.keepAwake.isActive {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.amberGlow)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.leading, 2)
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var rightCompactWing: some View {
        if let hud = appState.systemHUD.activeHUD {
            let frac = hud.isMuted ? 0.0 : min(max(hud.value, 0), 1)
            HStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.22))
                        Capsule(style: .continuous)
                            .fill(hudColor(hud))
                            .frame(width: max(4, geo.size.width * frac))
                    }
                }
                .frame(width: 48, height: 6)

                Text("\(Int(round(frac * 100)))%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 32, alignment: .trailing)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 9)
        } else if let agent = activeRunningOrWaitingAgent {
            // Right wing: Coffee -> Music Wave -> Pomodoro Countdown -> Agent Status
            HStack(spacing: 5) {
                if appState.keepAwake.isActive {
                    keepAwakeMicroBadge
                }

                if let track = appState.mediaService.activePlayingTrack {
                    AudioVisualizerView(
                        isPlaying: track.isPlaying,
                        accentColor: track.accentColor,
                        barCount: 3,
                        maxHeight: 13,
                        barWidth: 2.0,
                        spacing: 1.5
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.selectTab(.music)
                    }
                }

                if isPomodoroActive {
                    Text(appState.pomodoro.formattedRemaining)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(pomodoroAccentColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.selectTab(.pomodoro)
                        }
                }

                Text(agent.status.label)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(agentCompactColor(agent.status))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if agent.status == .waiting {
                            appState.agentMonitor.activateAgentApp(agent)
                        } else {
                            appState.selectTab(.agent)
                        }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 9)
        } else if isPomodoroActive {
            // Right wing: Coffee -> Music Wave -> Focus Countdown
            HStack(spacing: 5) {
                if appState.keepAwake.isActive {
                    keepAwakeMicroBadge
                }

                if let track = appState.mediaService.activePlayingTrack {
                    AudioVisualizerView(
                        isPlaying: track.isPlaying,
                        accentColor: track.accentColor,
                        barCount: 3,
                        maxHeight: 13,
                        barWidth: 2.0,
                        spacing: 1.5
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.selectTab(.music)
                    }
                }

                Text(appState.pomodoro.formattedRemaining)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(pomodoroAccentColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.selectTab(.pomodoro)
                    }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 9)
        } else if let track = appState.mediaService.activePlayingTrack {
            HStack(spacing: 5) {
                if appState.keepAwake.isActive {
                    keepAwakeMicroBadge
                }

                AudioVisualizerView(
                    isPlaying: track.isPlaying,
                    accentColor: track.accentColor,
                    barCount: 5,
                    maxHeight: 16,
                    barWidth: 2.3,
                    spacing: 1.9
                )
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 9)
        } else if appState.keepAwake.isActive {
            Circle()
                .fill(Color.amberGlow)
                .frame(width: 6.5, height: 6.5)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 10)
        } else {
            EmptyView()
        }
    }

    private var keepAwakeMicroBadge: some View {
        Image(systemName: "cup.and.saucer.fill")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.amberGlow)
    }

    private var activeRunningOrWaitingAgent: AgentSession? {
        if let waiting = appState.agentMonitor.sessions.first(where: { $0.status == .waiting }) {
            return waiting
        }
        return appState.agentMonitor.sessions.first(where: { $0.status == .running })
    }

    private func compactSquareArtwork(_ track: NowPlayingTrack, size: CGFloat) -> some View {
        Group {
            if let art = track.artwork {
                Image(nsImage: art)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.48, weight: .bold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func hudIconName(_ hud: ActiveHUD) -> String {
        switch hud.kind {
        case .volume:
            if hud.isMuted || hud.value <= 0.01 { return "speaker.slash.fill" }
            if hud.value < 0.35 { return "speaker.wave.1.fill" }
            if hud.value < 0.7 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return "sun.max.fill"
        }
    }

    private func hudColor(_ hud: ActiveHUD) -> Color {
        switch hud.kind {
        case .volume:
            return hud.isMuted ? .red : Color(red: 0.35, green: 0.78, blue: 1.0)
        case .brightness:
            return Color(red: 1.0, green: 0.78, blue: 0.25)
        }
    }

    private func agentCompactColor(_ status: AgentStatus) -> Color {
        switch status {
        case .running: return Color(red: 0.36, green: 0.72, blue: 1.0)
        case .waiting: return Color(red: 1.0, green: 0.72, blue: 0.22)
        case .done: return Color(red: 0.25, green: 0.87, blue: 0.56)
        case .error: return .red
        case .idle: return .white.opacity(0.6)
        }
    }

    // MARK: - Expanded State (Toolbar sits cleanly below 32pt menu bar to prevent Thaw conflict)

    private var expandedContent: some View {
        VStack(spacing: 0) {
            // Pure black hardware camera/menu-bar spacer — zero interactive buttons in y = 0...32pt
            Color.clear
                .frame(height: geometry.closedHeight)

            expandedToolbar
                .frame(height: 26)

            Group {
                switch appState.activeTab {
                case .music:
                    MusicPanelView(mediaService: appState.mediaService)
                case .mixer:
                    AudioMixerPanelView(systemHUD: appState.systemHUD, audioMixer: appState.audioMixer)
                case .performance:
                    PerformancePanelView(systemMonitor: appState.systemMonitor)
                case .clipboard:
                    ClipboardPanelView(clipboard: appState.clipboard)
                case .agent:
                    AgentPanelView(agentMonitor: appState.agentMonitor)
                case .pomodoro:
                    PomodoroPanelView(pomodoro: appState.pomodoro)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 6)
        }
    }

    private var expandedToolbar: some View {
        let leftTabs: [NotchTab] = [.music, .mixer, .performance, .clipboard, .agent]
        let isPomodoroSelected = appState.activeTab == .pomodoro

        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(leftTabs) { tab in
                    let selected = appState.activeTab == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            appState.activeTab = tab
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(selected ? .black : .white.opacity(0.72))
                                .frame(width: 22, height: 21)
                                .background(
                                    selected ? Color.white : Color.white.opacity(0.09),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )

                            if tab == .agent && (appState.agentMonitor.hasRunningAgent || appState.agentMonitor.hasWaitingAgent) {
                                Circle()
                                    .fill(appState.agentMonitor.hasWaitingAgent ? Color.orange : Color(red: 0.36, green: 0.72, blue: 1.0))
                                    .frame(width: 4.5, height: 4.5)
                                    .offset(x: 1, y: -1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(tab.title)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        appState.activeTab = .pomodoro
                    }
                } label: {
                    Image(systemName: "timer")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(
                            isPomodoroSelected
                                ? .black
                                : (appState.pomodoro.isRunning ? Color(red: 1.0, green: 0.48, blue: 0.28) : .white.opacity(0.72))
                        )
                        .frame(width: 22, height: 21)
                        .background(
                            isPomodoroSelected
                                ? Color.white
                                : (appState.pomodoro.isRunning ? Color(red: 1.0, green: 0.48, blue: 0.28).opacity(0.18) : Color.white.opacity(0.09)),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help(appState.pomodoro.isRunning ? "专注倒计时 \(appState.pomodoro.formattedRemaining)" : "番茄专注")

                headerActionButton(
                    icon: appState.keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                    isActive: appState.keepAwake.isActive,
                    activeColor: .amberGlow,
                    help: appState.keepAwake.isActive ? "保持唤醒：已开启" : "保持唤醒（防息屏）"
                ) {
                    appState.keepAwake.toggle()
                }

                headerActionButton(
                    icon: "record.circle",
                    isActive: false,
                    activeColor: .red,
                    help: "一键调起 macOS 系统录屏"
                ) {
                    appState.triggerScreenRecord()
                }

                headerActionButton(
                    icon: appState.isPinned ? "pin.fill" : "pin",
                    isActive: appState.isPinned,
                    activeColor: Color(red: 0.35, green: 0.72, blue: 1.0),
                    help: appState.isPinned ? "取消固定" : "固定展开"
                ) {
                    appState.togglePinned()
                }

                headerActionButton(
                    icon: "power",
                    isActive: true,
                    activeColor: Color(red: 0.96, green: 0.36, blue: 0.36),
                    help: "退出 NotchFlow"
                ) {
                    appState.quitApp()
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private func headerActionButton(
        icon: String,
        isActive: Bool,
        activeColor: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isActive ? activeColor : .white.opacity(0.72))
                .frame(width: 21, height: 21)
                .background(
                    isActive ? activeColor.opacity(0.18) : Color.white.opacity(0.08),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private extension Color {
    static let amberGlow = Color(red: 1.0, green: 0.72, blue: 0.24)
}
