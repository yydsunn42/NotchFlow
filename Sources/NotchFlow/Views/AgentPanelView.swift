import SwiftUI

struct AgentPanelView: View {
    @ObservedObject var agentMonitor: AgentMonitorService

    var body: some View {
        VStack(spacing: 8) {
            headerBar

            if agentMonitor.sessions.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(agentMonitor.sessions) { session in
                            sessionCard(session)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var headerBar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(agentMonitor.serverRunning ? Color(red: 0.25, green: 0.87, blue: 0.56) : Color.orange)
                    .frame(width: 6, height: 6)

                Text("127.0.0.1:\(agentMonitor.serverPort)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(Color.white.opacity(0.08), in: Capsule())

            if let banner = agentMonitor.lastEventBanner {
                Text(banner)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(red: 0.25, green: 0.87, blue: 0.56))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            actionPill("测试") {
                agentMonitor.sendDemoEvent()
            }

            actionPill("配置") {
                agentMonitor.openIntegrationsFolder()
            }

            actionPill("复制") {
                agentMonitor.copyCurlExample()
            }

            if !agentMonitor.sessions.isEmpty {
                actionPill("清理") {
                    agentMonitor.clearFinishedSessions()
                }
            }
        }
    }

    private func actionPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.84))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.09), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func sessionCard(_ session: AgentSession) -> some View {
        let color = statusColor(session.status)

        return HStack(spacing: 10) {
            WorkingAgentBadgeView(kind: session.kind, status: session.status, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.agentName)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(color.opacity(0.15), in: Capsule())

                    Text(session.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                }

                Text(session.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(session.status.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(color)

                Text(relativeTime(session.updatedAt))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture {
            agentMonitor.activateAgentApp(session)
        }
        .help("点击切回对应 Agent 窗口")
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color(red: 0.45, green: 0.72, blue: 1.0).opacity(0.75))
            Text("等待 Antigravity / Codex 工作动态")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text("已自动监听本地会话日志与 127.0.0.1:47891 接口，也可以点上方「接入配置」或「测试」查看效果")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.48))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func statusColor(_ status: AgentStatus) -> Color {
        switch status {
        case .running: return Color(red: 0.36, green: 0.72, blue: 1.0)
        case .waiting: return Color(red: 1.0, green: 0.72, blue: 0.22)
        case .done: return Color(red: 0.25, green: 0.87, blue: 0.56)
        case .error: return Color(red: 0.96, green: 0.32, blue: 0.32)
        case .idle: return Color.white.opacity(0.5)
        }
    }

    private func relativeTime(_ date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 10 { return "刚刚" }
        if diff < 60 { return "\(diff)s" }
        return "\(diff / 60)m"
    }
}
