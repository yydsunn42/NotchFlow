import AppKit
import Foundation
import Network

enum AgentKind: String, Codable, CaseIterable, Sendable {
    case antigravity
    case codex
    case claude
    case gemini
    case custom

    var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .custom: return "Agent"
        }
    }

    var defaultBundleId: String? {
        switch self {
        case .antigravity: return "com.google.antigravity"
        case .codex: return "com.apple.Terminal"
        case .claude: return "com.anthropic.claudefordesktop"
        case .gemini: return "com.google.antigravity"
        case .custom: return nil
        }
    }
}

enum AgentStatus: String, Codable, Sendable {
    case running
    case waiting
    case done
    case error
    case idle

    var label: String {
        switch self {
        case .running: return "工作中"
        case .waiting: return "待确认"
        case .done: return "已完成"
        case .error: return "出错"
        case .idle: return "空闲"
        }
    }
}

struct AgentSession: Identifiable, Sendable {
    let id: String
    var agentName: String
    var kind: AgentKind
    var status: AgentStatus
    var title: String
    var detail: String
    var updatedAt: Date
    var runningStartedAt: Date?
    var appBundleId: String?
    var isFromHook: Bool
    var turnKey: String? = nil
    var waitingKey: String? = nil
    var waitingReason: String? = nil
    var isAuthPrompt: Bool = false

    var alertTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return agentName
    }
}

private struct CachedLogEntry: Sendable {
    let modDate: Date
    let fileSize: UInt64
    let session: AgentSession?
    let needsAgeReeval: Bool
}

/// Monitors AI coding agents (Antigravity, Codex, and custom scripts) via an embedded
/// local HTTP server (127.0.0.1:47891) plus passive local session activity sniffing.
@MainActor
final class AgentMonitorService: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var serverPort: UInt16 = 47891
    @Published private(set) var serverRunning: Bool = false
    @Published private(set) var lastEventBanner: String?

    var onStatusAlert: ((AgentSession) -> Void)?
    var debugMediaProvider: (() -> [String: Any])?

    private var listener: NWListener?
    private var sniffTimer: Timer?
    private var bannerClearTask: Task<Void, Never>?
    private var lastSoundPlayedAt: Date = .distantPast
    private var pendingDoneAlertTasks: [String: Task<Void, Never>] = [:]
    private var alertedDoneTurnKeys: [String: String] = [:]
    private var alertedWaitingKeys: [String: String] = [:]
    private var hasCompletedInitialSniff: Bool = false
    private var logFileCache: [String: CachedLogEntry] = [:]

    var hasRunningAgent: Bool {
        sessions.contains { $0.status == .running }
    }

    var hasWaitingAgent: Bool {
        sessions.contains { $0.status == .waiting }
    }

    var primaryCompactStatus: AgentSession? {
        if let waiting = sessions.first(where: { $0.status == .waiting }) {
            return waiting
        }
        if let running = sessions.first(where: { $0.status == .running }) {
            return running
        }
        if let recentDone = sessions.first(where: {
            $0.status == .done && Date().timeIntervalSince($0.updatedAt) < 12
        }) {
            return recentDone
        }
        return nil
    }

    init() {
        startHTTPServer()
        startSniffing()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        serverRunning = false
        sniffTimer?.invalidate()
        sniffTimer = nil
        bannerClearTask?.cancel()
        for task in pendingDoneAlertTasks.values {
            task.cancel()
        }
        pendingDoneAlertTasks.removeAll()
    }

    // MARK: - Actions

    func activateAgentApp(_ session: AgentSession) {
        let runningApps = NSWorkspace.shared.runningApplications
        var matchedApp: NSRunningApplication?

        let candidates: [String] = [
            session.appBundleId,
            session.kind.defaultBundleId,
            "com.googlecode.iterm2",
            "com.apple.Terminal"
        ].compactMap { $0 }

        for bundleId in candidates {
            if let app = runningApps.first(where: { $0.bundleIdentifier == bundleId }) {
                matchedApp = app
                break
            }
        }

        if matchedApp == nil && session.kind == .codex {
            matchedApp = runningApps.first {
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                let name = ($0.localizedName ?? "").lowercased()
                if bid.contains("openai.codex") { return true }
                if name == "codex" || (name.contains("codex") && !name.contains("codexbar")) { return true }
                return false
            }
        }

        if matchedApp == nil && (session.kind == .antigravity || session.kind == .gemini) {
            matchedApp = runningApps.first {
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                let name = ($0.localizedName ?? "").lowercased()
                return bid.contains("antigravity") || name.contains("antigravity")
            }
        }

        guard let target = matchedApp else { return }
        target.activate(options: [.activateAllWindows])
        if let url = target.bundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        }
    }

    func clearFinishedSessions() {
        sessions.removeAll { $0.status == .done || $0.status == .idle || $0.status == .error }
    }

    func sendDemoEvent() {
        let demoID = "demo-agent-task"
        upsertSession(
            id: demoID,
            agentName: "Antigravity",
            kind: .antigravity,
            status: .running,
            title: "演示：正在执行构建与代码检查",
            detail: "工作中",
            appBundleId: nil,
            isFromHook: true,
            forceAlert: false
        )

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.upsertSession(
                id: demoID,
                agentName: "Antigravity",
                kind: .antigravity,
                status: .done,
                title: "演示：任务执行完成",
                detail: "点击卡片可快速切回对应终端或编辑器",
                appBundleId: nil,
                isFromHook: true,
                forceAlert: true
            )
        }
    }

    func openIntegrationsFolder() {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("integrations"),
           FileManager.default.fileExists(atPath: resURL.path)
        {
            NSWorkspace.shared.open(resURL)
            return
        }
        let cwdDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("integrations")
        if FileManager.default.fileExists(atPath: cwdDir.path) {
            NSWorkspace.shared.open(cwdDir)
        }
    }

    func copyCurlExample() {
        let cmd = """
        curl -s -X POST http://127.0.0.1:\(serverPort)/api/agent/status -H 'Content-Type: application/json' -d '{"agent":"codex","status":"running","title":"正在重构模块","detail":"运行测试中"}'
        """
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(cmd, forType: .string)
        showBanner("已复制通用上报命令")
    }

    // MARK: - Embedded Loopback HTTP Server (127.0.0.1:47891)

    private func startHTTPServer() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let port = NWEndpoint.Port(rawValue: serverPort) ?? 47891
            let newListener = try NWListener(using: params, on: port)

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.serverRunning = true
                    case .failed, .cancelled:
                        self?.serverRunning = false
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            newListener.start(queue: DispatchQueue.global(qos: .utility))
            listener = newListener
        } catch {
            serverRunning = false
        }
    }

    private nonisolated func handleConnection(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue.global(qos: .utility))
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private nonisolated func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            if let parsed = Self.tryParseHTTPRequest(accumulated) {
                Task { @MainActor in
                    let response = self.routeRequest(method: parsed.method, path: parsed.path, body: parsed.body)
                    self.sendHTTPResponse(connection: connection, status: response.status, jsonBody: response.json)
                }
                return
            }

            if isComplete || error != nil || accumulated.count > 262_144 {
                connection.cancel()
                return
            }

            self.receiveHTTPRequest(on: connection, buffer: accumulated)
        }
    }

    private nonisolated static func tryParseHTTPRequest(_ data: Data) -> (method: String, path: String, body: Data)? {
        guard let separatorRange = data.range(of: Data("\r\n\r\n".utf8)) else {
            return nil
        }
        let headerData = data.subdata(in: 0..<separatorRange.lowerBound)
        guard let headerStr = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = lower.replacingOccurrences(of: "content-length:", with: "").trimmingCharacters(in: .whitespaces)
                contentLength = Int(val) ?? 0
            }
        }

        let bodyStart = separatorRange.upperBound
        let availableBody = data.count - bodyStart
        if availableBody < contentLength {
            return nil
        }
        let body = data.subdata(in: bodyStart..<(bodyStart + min(contentLength, availableBody)))
        return (method, path, body)
    }

    private nonisolated func sendHTTPResponse(connection: NWConnection, status: String, jsonBody: String) {
        let bodyData = Data(jsonBody.utf8)
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var payload = Data(headers.utf8)
        payload.append(bodyData)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func routeRequest(method: String, path: String, body: Data) -> (status: String, json: String) {
        if method == "GET" && path == "/health" {
            return ("200 OK", "{\"ok\":true,\"app\":\"NotchFlow\",\"port\":\(serverPort)}")
        }

        if method == "GET" && path == "/api/debug/media" {
            let info = debugMediaProvider?() ?? [:]
            if let data = try? JSONSerialization.data(withJSONObject: info),
               let str = String(data: data, encoding: .utf8)
            {
                return ("200 OK", str)
            }
            return ("200 OK", "{}")
        }

        if method == "GET" && path == "/api/agents" {
            let items: [[String: Any]] = sessions.map { s in
                [
                    "id": s.id,
                    "agent": s.agentName,
                    "kind": s.kind.rawValue,
                    "status": s.status.rawValue,
                    "title": s.title,
                    "detail": s.detail,
                    "updatedAt": ISO8601DateFormatter().string(from: s.updatedAt)
                ]
            }
            if let data = try? JSONSerialization.data(withJSONObject: ["sessions": items]),
               let str = String(data: data, encoding: .utf8)
            {
                return ("200 OK", str)
            }
            return ("200 OK", "{\"sessions\":[]}")
        }

        if method == "POST" && (path == "/api/agent/status" || path == "/agent/status") {
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                return ("400 Bad Request", "{\"ok\":false,\"error\":\"invalid_json\"}")
            }
            let rawAgent = (obj["agent"] as? String) ?? "custom"
            let kind = AgentKind(rawValue: rawAgent.lowercased()) ?? {
                let lower = rawAgent.lowercased()
                if lower.contains("anti") || lower.contains("agy") { return .antigravity }
                if lower.contains("gemini") { return .gemini }
                if lower.contains("codex") || lower.contains("openai") { return .codex }
                if lower.contains("claude") { return .claude }
                return .custom
            }()
            let id = (obj["id"] as? String) ?? "\(kind.rawValue)-default"
            let rawStatus = ((obj["status"] as? String) ?? "running").lowercased()
            let status = AgentStatus(rawValue: rawStatus) ?? .running
            let title = (obj["title"] as? String) ?? "\(kind.displayName) 任务"
            let detail = (obj["detail"] as? String) ?? status.label
            let bundleId = obj["appBundleId"] as? String
            let important = (obj["important"] as? Bool) ?? false
            let turnKey = obj["turnId"] as? String
            let waitingKey = obj["waitingId"] as? String
            let waitingReason = obj["waitingReason"] as? String
            let isAuthPrompt = (obj["isAuth"] as? Bool) ?? (status == .waiting)

            upsertSession(
                id: id,
                agentName: (obj["agent"] as? String) ?? kind.displayName,
                kind: kind,
                status: status,
                title: title,
                detail: detail,
                appBundleId: bundleId,
                isFromHook: true,
                forceAlert: important,
                turnKey: turnKey,
                waitingKey: waitingKey,
                waitingReason: waitingReason,
                isAuthPrompt: isAuthPrompt
            )
            return ("200 OK", "{\"ok\":true}")
        }

        if method == "DELETE" && path.hasPrefix("/api/agent/") {
            let targetId = String(path.dropFirst("/api/agent/".count))
            pendingDoneAlertTasks[targetId]?.cancel()
            pendingDoneAlertTasks.removeValue(forKey: targetId)
            sessions.removeAll { $0.id == targetId }
            return ("200 OK", "{\"ok\":true}")
        }

        return ("404 Not Found", "{\"ok\":false,\"error\":\"not_found\"}")
    }

    private func upsertSession(
        id: String,
        agentName: String,
        kind: AgentKind,
        status: AgentStatus,
        title: String,
        detail: String,
        appBundleId: String?,
        isFromHook: Bool,
        forceAlert: Bool = false,
        turnKey: String? = nil,
        waitingKey: String? = nil,
        waitingReason: String? = nil,
        isAuthPrompt: Bool = false,
        isInitialSeed: Bool = false,
        sourceAge: TimeInterval = 0,
        sourceUpdatedAt: Date? = nil
    ) {
        let now = Date()
        let effectiveUpdatedAt = sourceUpdatedAt ?? now
        if let idx = sessions.firstIndex(where: { $0.id == id }) {
            let prevStatus = sessions[idx].status
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let nextTitle = cleanTitle.isEmpty ? sessions[idx].title : cleanTitle

            let resolvedTurnKey: String = {
                if let turnKey, !turnKey.isEmpty { return turnKey }
                if status == .running && prevStatus != .running {
                    return "run-\(Int(now.timeIntervalSince1970 * 1000))"
                }
                return sessions[idx].turnKey ?? nextTitle
            }()

            let resolvedWaitingKey: String? = {
                if status != .waiting { return nil }
                if let waitingKey, !waitingKey.isEmpty { return waitingKey }
                if let existing = sessions[idx].waitingKey, prevStatus == .waiting { return existing }
                return "w-\(Int(now.timeIntervalSince1970 * 1000))"
            }()

            let isUnchanged = (prevStatus == status)
                && (sessions[idx].title == nextTitle)
                && (sessions[idx].detail == detail)
                && (sessions[idx].waitingReason == waitingReason)
                && (sessions[idx].isAuthPrompt == isAuthPrompt)
                && (sessions[idx].turnKey == resolvedTurnKey)
                && (sessions[idx].waitingKey == resolvedWaitingKey)
                && (sessions[idx].agentName == agentName)
                && (sessions[idx].kind == kind)
                && abs(sessions[idx].updatedAt.timeIntervalSince(effectiveUpdatedAt)) < 0.5

            if isUnchanged && !isInitialSeed && !forceAlert {
                return
            }

            if status == .running {
                pendingDoneAlertTasks[id]?.cancel()
                pendingDoneAlertTasks.removeValue(forKey: id)
                if prevStatus != .running {
                    sessions[idx].runningStartedAt = now
                }
            }

            sessions[idx].title = nextTitle
            sessions[idx].agentName = agentName
            sessions[idx].kind = kind
            sessions[idx].status = status
            sessions[idx].detail = detail
            sessions[idx].updatedAt = effectiveUpdatedAt
            if let appBundleId { sessions[idx].appBundleId = appBundleId }
            sessions[idx].isFromHook = sessions[idx].isFromHook || isFromHook
            sessions[idx].waitingReason = waitingReason
            sessions[idx].isAuthPrompt = isAuthPrompt
            sessions[idx].turnKey = resolvedTurnKey
            sessions[idx].waitingKey = resolvedWaitingKey

            if isInitialSeed {
                if status == .done {
                    alertedDoneTurnKeys[id] = resolvedTurnKey
                } else if status == .waiting, let wKey = resolvedWaitingKey {
                    alertedWaitingKeys[id] = wKey
                }
            } else {
                if status == .done {
                    let shouldAlert = (prevStatus == .running || prevStatus == .waiting || forceAlert)
                        && alertedDoneTurnKeys[id] != resolvedTurnKey
                    if shouldAlert {
                        triggerDebouncedDoneAlert(for: sessions[idx], turnKey: resolvedTurnKey, immediate: forceAlert)
                    }
                    sessions[idx].runningStartedAt = nil
                } else if status == .waiting {
                    if let wKey = resolvedWaitingKey, alertedWaitingKeys[id] != wKey {
                        alertedWaitingKeys[id] = wKey
                        notifyTransition(session: sessions[idx], status: .waiting)
                        onStatusAlert?(sessions[idx])
                    }
                    sessions[idx].runningStartedAt = nil
                } else if status == .error, prevStatus != .error {
                    notifyTransition(session: sessions[idx], status: .error)
                    onStatusAlert?(sessions[idx])
                    sessions[idx].runningStartedAt = nil
                }
            }
        } else {
            let resolvedTurnKey = (turnKey?.isEmpty == false)
                ? turnKey!
                : "run-\(Int(now.timeIntervalSince1970 * 1000))"
            let resolvedWaitingKey: String? = status == .waiting
                ? ((waitingKey?.isEmpty == false) ? waitingKey! : "w-\(Int(now.timeIntervalSince1970 * 1000))")
                : nil

            let newSession = AgentSession(
                id: id,
                agentName: agentName,
                kind: kind,
                status: status,
                title: title,
                detail: detail,
                updatedAt: effectiveUpdatedAt,
                runningStartedAt: status == .running ? now : nil,
                appBundleId: appBundleId,
                isFromHook: isFromHook,
                turnKey: resolvedTurnKey,
                waitingKey: resolvedWaitingKey,
                waitingReason: waitingReason,
                isAuthPrompt: isAuthPrompt
            )
            sessions.insert(newSession, at: 0)

            if isInitialSeed {
                if status == .done {
                    alertedDoneTurnKeys[id] = resolvedTurnKey
                } else if status == .waiting, let wKey = resolvedWaitingKey {
                    alertedWaitingKeys[id] = wKey
                }
            } else {
                if status == .waiting, let wKey = resolvedWaitingKey, alertedWaitingKeys[id] != wKey {
                    alertedWaitingKeys[id] = wKey
                    notifyTransition(session: newSession, status: .waiting)
                    onStatusAlert?(newSession)
                } else if status == .error {
                    notifyTransition(session: newSession, status: .error)
                    onStatusAlert?(newSession)
                } else if status == .done && (forceAlert || sourceAge < 20), alertedDoneTurnKeys[id] != resolvedTurnKey {
                    triggerDebouncedDoneAlert(for: newSession, turnKey: resolvedTurnKey, immediate: forceAlert)
                }
            }
        }

        sortSessions()
    }

    private func triggerDebouncedDoneAlert(for session: AgentSession, turnKey: String, immediate: Bool) {
        let sid = session.id
        pendingDoneAlertTasks[sid]?.cancel()

        if alertedDoneTurnKeys[sid] == turnKey {
            return
        }

        if immediate {
            alertedDoneTurnKeys[sid] = turnKey
            notifyTransition(session: session, status: .done)
            onStatusAlert?(session)
            return
        }

        pendingDoneAlertTasks[sid] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.pendingDoneAlertTasks.removeValue(forKey: sid)
            guard let current = self.sessions.first(where: { $0.id == sid }),
                  current.status == .done
            else { return }
            let currentTurnKey = current.turnKey ?? turnKey
            guard self.alertedDoneTurnKeys[sid] != currentTurnKey else { return }
            self.alertedDoneTurnKeys[sid] = currentTurnKey
            self.notifyTransition(session: current, status: .done)
            self.onStatusAlert?(current)
        }
    }

    private func notifyTransition(session: AgentSession, status: AgentStatus) {
        let now = Date()
        let canPlaySound = now.timeIntervalSince(lastSoundPlayedAt) >= 0.6
        let taskTitle = session.alertTitle

        switch status {
        case .running:
            break
        case .done:
            if canPlaySound {
                playGentleSound("Hero", volume: 0.48)
                lastSoundPlayedAt = now
            }
            showBanner("\(taskTitle) 已完成")
        case .waiting:
            if canPlaySound {
                playGentleSound("Purr", volume: 0.44)
                lastSoundPlayedAt = now
            }
            showBanner(session.waitingReason ?? "\(taskTitle) 等待确认")
        case .error:
            if canPlaySound {
                playGentleSound("Blow", volume: 0.40)
                lastSoundPlayedAt = now
            }
            showBanner("\(taskTitle) 执行异常")
        case .idle:
            break
        }
    }

    private func playGentleSound(_ name: String, volume: Float) {
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = volume
        sound.play()
    }

    private func showBanner(_ text: String) {
        lastEventBanner = text
        bannerClearTask?.cancel()
        bannerClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.lastEventBanner = nil
        }
    }

    private func sortSessions() {
        func priority(_ s: AgentStatus) -> Int {
            switch s {
            case .waiting: return 0
            case .running: return 1
            case .error: return 2
            case .done: return 3
            case .idle: return 4
            }
        }
        sessions.sort {
            let p0 = priority($0.status)
            let p1 = priority($1.status)
            if p0 != p1 { return p0 < p1 }
            return $0.updatedAt > $1.updatedAt
        }
        if sessions.count > 16 {
            sessions = Array(sessions.prefix(16))
        }
    }

    // MARK: - Passive Local Activity Sniffer (Zero-Config Fallback)

    private func startSniffing() {
        sniffLocalSessions()
        let t = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sniffLocalSessions()
            }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        sniffTimer = t
    }

    private func sniffLocalSessions() {
        let cacheSnapshot = logFileCache
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let now = Date()
            let scanResult = Self.scanLocalAgentLogs(now: now, cache: cacheSnapshot)
            Task { @MainActor in
                guard let self else { return }
                self.logFileCache = scanResult.updatedCache
                let isInitialSeed = !self.hasCompletedInitialSniff
                self.hasCompletedInitialSniff = true

                var seenIds = Set<String>()
                for item in scanResult.sessions {
                    seenIds.insert(item.id)
                    if let existing = self.sessions.first(where: { $0.id == item.id }),
                       existing.isFromHook,
                       Date().timeIntervalSince(existing.updatedAt) < 120
                    {
                        continue
                    }
                    let sourceAge = max(0, now.timeIntervalSince(item.updatedAt))
                    self.upsertSession(
                        id: item.id,
                        agentName: item.agentName,
                        kind: item.kind,
                        status: item.status,
                        title: item.title,
                        detail: item.detail,
                        appBundleId: item.appBundleId,
                        isFromHook: false,
                        turnKey: item.turnKey,
                        waitingKey: item.waitingKey,
                        waitingReason: item.waitingReason,
                        isAuthPrompt: item.isAuthPrompt,
                        isInitialSeed: isInitialSeed,
                        sourceAge: sourceAge,
                        sourceUpdatedAt: item.updatedAt
                    )
                }

                // Sweep any non-hook session stuck in running/waiting after leaving active scan or >= 300s
                var sweptAny = false
                for i in self.sessions.indices {
                    guard !self.sessions[i].isFromHook,
                          self.sessions[i].status == .running || self.sessions[i].status == .waiting
                    else { continue }
                    let missingOrExpired = !seenIds.contains(self.sessions[i].id)
                        || now.timeIntervalSince(self.sessions[i].updatedAt) >= 300
                    if missingOrExpired {
                        let sid = self.sessions[i].id
                        self.pendingDoneAlertTasks[sid]?.cancel()
                        self.pendingDoneAlertTasks.removeValue(forKey: sid)
                        self.sessions[i].status = .idle
                        self.sessions[i].detail = "空闲"
                        self.sessions[i].waitingKey = nil
                        self.sessions[i].waitingReason = nil
                        self.sessions[i].runningStartedAt = nil
                        sweptAny = true
                    }
                }
                if sweptAny {
                    self.sortSessions()
                }
            }
        }
    }

    private nonisolated static func scanLocalAgentLogs(
        now: Date = Date(),
        cache: [String: CachedLogEntry]
    ) -> (sessions: [AgentSession], updatedCache: [String: CachedLogEntry]) {
        var found: [AgentSession] = []
        var updatedCache: [String: CachedLogEntry] = [:]
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // 1. Sniff recent Antigravity brain transcripts (up to 8 concurrent sessions)
        let brainDir = home.appendingPathComponent(".gemini/antigravity/brain")
        if let convDirs = try? fm.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            var recentAgy: [(url: URL, cid: String, modDate: Date, fileSize: UInt64)] = []
            for dir in convDirs {
                let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                if let attrs = try? fm.attributesOfItem(atPath: transcript.path),
                   let modDate = attrs[.modificationDate] as? Date
                {
                    let age = now.timeIntervalSince(modDate)
                    if age < 900 {
                        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                        recentAgy.append((url: transcript, cid: dir.lastPathComponent, modDate: modDate, fileSize: size))
                    }
                }
            }
            recentAgy.sort { $0.modDate > $1.modDate }
            for entry in recentAgy.prefix(8) {
                let cacheKey = "agy:\(entry.cid)"
                let age = max(0, now.timeIntervalSince(entry.modDate))
                if let cached = cache[cacheKey],
                   cached.modDate == entry.modDate,
                   cached.fileSize == entry.fileSize
                {
                    let shouldReeval = cached.needsAgeReeval && (age < 8.0 || age >= 295.0)
                    if !shouldReeval {
                        updatedCache[cacheKey] = cached
                        if let s = cached.session {
                            found.append(s)
                        }
                        continue
                    }
                }
                if let session = parseAntigravityTranscript(
                    url: entry.url,
                    conversationId: entry.cid,
                    modDate: entry.modDate,
                    now: now
                ) {
                    let needsReeval = (session.status == .running || session.status == .waiting)
                    updatedCache[cacheKey] = CachedLogEntry(
                        modDate: entry.modDate,
                        fileSize: entry.fileSize,
                        session: session,
                        needsAgeReeval: needsReeval
                    )
                    found.append(session)
                } else {
                    updatedCache[cacheKey] = CachedLogEntry(
                        modDate: entry.modDate,
                        fileSize: entry.fileSize,
                        session: nil,
                        needsAgeReeval: false
                    )
                }
            }
        }

        // 2. Sniff recent Codex CLI sessions (only top recent YYYY/MM/DD dirs, up to 6 real user sessions)
        let codexDir = home.appendingPathComponent(".codex/sessions")
        if fm.fileExists(atPath: codexDir.path) {
            let searchDirs = recentCodexSessionDirectories(under: codexDir, fm: fm)
            var recentCodex: [(url: URL, name: String, modDate: Date, fileSize: UInt64)] = []
            for dir in searchDirs {
                guard let files = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for fileURL in files where fileURL.pathExtension == "jsonl" {
                    if let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                       let modDate = vals.contentModificationDate
                    {
                        let age = now.timeIntervalSince(modDate)
                        if age < 900 {
                            let size = UInt64(max(0, vals.fileSize ?? 0))
                            recentCodex.append((
                                url: fileURL,
                                name: fileURL.deletingPathExtension().lastPathComponent,
                                modDate: modDate,
                                fileSize: size
                            ))
                        }
                    }
                }
            }
            recentCodex.sort { $0.modDate > $1.modDate }
            var codexCollected = 0
            for entry in recentCodex.prefix(14) {
                if codexCollected >= 6 { break }
                let cacheKey = "codex:\(entry.url.path)"
                let age = max(0, now.timeIntervalSince(entry.modDate))
                if let cached = cache[cacheKey],
                   cached.modDate == entry.modDate,
                   cached.fileSize == entry.fileSize
                {
                    if cached.session == nil {
                        updatedCache[cacheKey] = cached
                        continue
                    }
                    let shouldReeval = cached.needsAgeReeval && (age < 26.0 || age >= 295.0)
                    if !shouldReeval {
                        updatedCache[cacheKey] = cached
                        if let s = cached.session {
                            found.append(s)
                            codexCollected += 1
                        }
                        continue
                    }
                }
                if let session = parseCodexSession(
                    url: entry.url,
                    name: entry.name,
                    modDate: entry.modDate,
                    now: now
                ) {
                    let needsReeval = (session.status == .running || session.status == .waiting)
                    updatedCache[cacheKey] = CachedLogEntry(
                        modDate: entry.modDate,
                        fileSize: entry.fileSize,
                        session: session,
                        needsAgeReeval: needsReeval
                    )
                    found.append(session)
                    codexCollected += 1
                } else {
                    updatedCache[cacheKey] = CachedLogEntry(
                        modDate: entry.modDate,
                        fileSize: entry.fileSize,
                        session: nil,
                        needsAgeReeval: false
                    )
                }
            }
        }

        return (found, updatedCache)
    }

    private nonisolated static func recentCodexSessionDirectories(under root: URL, fm: FileManager) -> [URL] {
        var dirs: [URL] = [root]
        guard let years = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return dirs }

        let yearDirs = years
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .prefix(2)

        var dayDirs: [URL] = []
        for yearDir in yearDirs {
            guard let months = try? fm.contentsOfDirectory(
                at: yearDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            let monthDirs = months
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .prefix(2)
            for monthDir in monthDirs {
                guard let days = try? fm.contentsOfDirectory(
                    at: monthDir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                let sortedDays = days
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .sorted { $0.lastPathComponent > $1.lastPathComponent }
                    .prefix(3)
                dayDirs.append(contentsOf: sortedDays)
            }
        }
        dirs.append(contentsOf: dayDirs.sorted { $0.path > $1.path }.prefix(3))
        return dirs
    }

    private nonisolated static func parseAntigravityTranscript(
        url: URL,
        conversationId: String,
        modDate: Date,
        now: Date
    ) -> AgentSession? {
        autoreleasepool {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard fileSize > 0 else { return nil }

            // Read head up to 16 KB for initial USER_INPUT topic fallback (UTF-8 safe line slicing)
            let headLimit: UInt64 = 16_384
            let headLen = Int(min(fileSize, headLimit))
            try? handle.seek(toOffset: 0)
            let headData = handle.readData(ofLength: headLen)
            var firstUserInputText = ""
            for line in decodeHeadLines(headData, isTruncated: fileSize > headLimit) where !line.isEmpty {
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      (obj["type"] as? String) == "USER_INPUT"
                else { continue }
                if let src = obj["source"] as? String {
                    let upper = src.uppercased()
                    if upper.contains("SUBAGENT") && upper != "USER_EXPLICIT" {
                        return nil
                    }
                }
                guard let content = obj["content"] as? String else { continue }
                let cleaned = cleanUserRequestTitle(content)
                if !cleaned.isEmpty {
                    firstUserInputText = cleaned
                    break
                }
            }

            // Read tail up to 98 KB for current task & completion state (UTF-8 safe line slicing)
            let tailWindow: UInt64 = 98_304
            let tailOffset: UInt64 = fileSize > tailWindow ? fileSize - tailWindow : 0
            try? handle.seek(toOffset: tailOffset)
            let tailData = handle.readDataToEndOfFile()
            let rawLines = decodeTailLines(tailData, isTruncated: tailOffset > 0)

            var lastUserInputStep = 0
            var lastUserInputText = ""
            var hasPendingBackgroundTask = false
            var lastObj: [String: Any]?

            for line in rawLines where !line.isEmpty {
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
                else { continue }

                let stepType = obj["type"] as? String ?? ""
                let stepStatus = obj["status"] as? String ?? ""
                let stepContent = obj["content"] as? String ?? ""

                if stepType == "USER_INPUT" {
                    if let idx = obj["step_index"] as? Int {
                        lastUserInputStep = idx
                    }
                    let cleaned = cleanUserRequestTitle(stepContent)
                    if !cleaned.isEmpty {
                        lastUserInputText = cleaned
                    }
                    hasPendingBackgroundTask = false
                } else if stepType == "SYSTEM_MESSAGE" {
                    hasPendingBackgroundTask = false
                } else if stepType == "GENERIC" {
                    if stepStatus == "RUNNING" || stepContent.contains("Tool is running as a background task") {
                        hasPendingBackgroundTask = true
                    }
                }

                lastObj = obj
            }

            guard let lastObj else { return nil }

            let taskTitle: String = {
                if lastUserInputText.count >= 5 { return truncateTitle(lastUserInputText, maxLen: 26) }
                if !firstUserInputText.isEmpty { return truncateTitle(firstUserInputText, maxLen: 26) }
                if !lastUserInputText.isEmpty { return truncateTitle(lastUserInputText, maxLen: 26) }
                return "Antigravity 会话 (\(conversationId.prefix(6)))"
            }()

            let lastStepIndex = (lastObj["step_index"] as? Int) ?? 0
            let lastType = lastObj["type"] as? String ?? ""
            let lastStatus = lastObj["status"] as? String ?? ""
            let lastContent = (lastObj["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let toolCalls = lastObj["tool_calls"] as? [[String: Any]] ?? []
            let age = max(0, now.timeIntervalSince(modDate))

            var status: AgentStatus?
            var detail = "工作中"
            var waitingReason: String?
            var isAuthPrompt = false

            if lastType == "PLANNER_RESPONSE" && !toolCalls.isEmpty {
                var matchedWaiting = false

                for call in toolCalls {
                    let name = (call["name"] as? String) ?? ""
                    let args = call["args"] as? [String: Any] ?? [:]

                    if name == "ask_question" {
                        if age >= 2.0 {
                            status = .waiting
                            detail = "等待选择"
                            waitingReason = "\(taskTitle) · 等待选择"
                            isAuthPrompt = false
                            matchedWaiting = true
                            break
                        }
                    } else if hasRequestFeedback(args["ArtifactMetadata"]) {
                        if age >= 2.0 {
                            status = .waiting
                            detail = "待确认"
                            waitingReason = "\(taskTitle) · 方案待确认"
                            isAuthPrompt = false
                            matchedWaiting = true
                            break
                        }
                    }
                }

                if !matchedWaiting {
                    if age < 300 {
                        status = .running
                        detail = "工作中"
                    } else {
                        status = .idle
                        detail = "空闲"
                    }
                }
            } else if lastType == "GENERIC" && lastStatus == "WAITING" {
                status = .waiting
                detail = "等待确认"
                waitingReason = "\(taskTitle) · 等待确认"
                isAuthPrompt = true
            } else if lastType == "PLANNER_RESPONSE" && lastStatus == "DONE" && toolCalls.isEmpty && !lastContent.isEmpty {
                if hasPendingBackgroundTask && age < 180 {
                    status = .running
                    detail = "后台任务运行中"
                } else {
                    status = .done
                    detail = "任务已完成"
                }
            } else if ["USER_INPUT", "GENERIC", "SYSTEM_MESSAGE", "CHECKPOINT", "PLANNER_RESPONSE"].contains(lastType) {
                if age < 300 {
                    status = .running
                    detail = "工作中"
                } else {
                    status = .idle
                    detail = "空闲"
                }
            }

            guard let resolvedStatus = status else { return nil }
            if resolvedStatus == .idle && age >= 300 {
                return AgentSession(
                    id: "sniff-antigravity-\(conversationId.prefix(8))",
                    agentName: "Antigravity",
                    kind: .antigravity,
                    status: .idle,
                    title: taskTitle,
                    detail: "空闲",
                    updatedAt: modDate,
                    runningStartedAt: nil,
                    appBundleId: "com.google.antigravity",
                    isFromHook: false,
                    turnKey: "u-\(lastUserInputStep)",
                    waitingKey: nil,
                    waitingReason: nil,
                    isAuthPrompt: false
                )
            }

            return AgentSession(
                id: "sniff-antigravity-\(conversationId.prefix(8))",
                agentName: "Antigravity",
                kind: .antigravity,
                status: resolvedStatus,
                title: taskTitle,
                detail: detail,
                updatedAt: modDate,
                runningStartedAt: nil,
                appBundleId: "com.google.antigravity",
                isFromHook: false,
                turnKey: "u-\(lastUserInputStep)",
                waitingKey: resolvedStatus == .waiting ? "w-\(lastStepIndex)" : nil,
                waitingReason: waitingReason.map { truncateTitle($0, maxLen: 34) },
                isAuthPrompt: isAuthPrompt
            )
        }
    }

    private nonisolated static func parseCodexSession(
        url: URL,
        name: String,
        modDate: Date,
        now: Date
    ) -> AgentSession? {
        autoreleasepool {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard fileSize > 0 else { return nil }

            let headLimit: UInt64 = 16_384
            let headLen = Int(min(fileSize, headLimit))
            try? handle.seek(toOffset: 0)
            let headData = handle.readData(ofLength: headLen)
            var firstPrompt = ""
            for line in decodeHeadLines(headData, isTruncated: fileSize > headLimit) where !line.isEmpty {
                if let lineData = line.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                   (obj["type"] as? String) == "session_meta",
                   let payload = obj["payload"] as? [String: Any]
                {
                    // Subagent/guardian/memory threads use a dictionary source or subagent marker; skip them.
                    if payload["source"] is [String: Any] {
                        return nil
                    }
                    if let srcStr = payload["source"] as? String {
                        let lower = srcStr.lowercased()
                        if lower.contains("subagent") || lower.contains("guardian") || lower.contains("memory") {
                            return nil
                        }
                    }
                }
                if firstPrompt.isEmpty, let p = extractCodexUserMessage(from: line) {
                    if p.hasPrefix("The following is the Codex") {
                        return nil
                    }
                    firstPrompt = p
                }
            }

            let tailWindow: UInt64 = 131_072
            let tailOffset: UInt64 = fileSize > tailWindow ? fileSize - tailWindow : 0
            try? handle.seek(toOffset: tailOffset)
            let tailData = handle.readDataToEndOfFile()
            let rawLines = decodeTailLines(tailData, isTruncated: tailOffset > 0)

            var lastPrompt = ""
            var promptCount = 0
            var isTurnActive = false
            var sawTaskComplete = false
            var lastTurnId: String?
            var lastApprovalReason: String?
            var waitingIndex = 0

            for (i, line) in rawLines.enumerated() where !line.isEmpty {
                if let p = extractCodexUserMessage(from: line) {
                    promptCount += 1
                    lastPrompt = p
                    isTurnActive = true
                    sawTaskComplete = false
                    lastApprovalReason = nil
                }
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
                else { continue }

                let topType = obj["type"] as? String ?? ""
                let payload = obj["payload"] as? [String: Any]
                let payloadType = (payload?["type"] as? String) ?? topType
                if let tid = (payload?["turn_id"] as? String) ?? (payload?["root_turn_id"] as? String), !tid.isEmpty {
                    lastTurnId = tid
                }

                if payloadType == "exec_approval_request" || payloadType == "apply_patch_approval_request" {
                    waitingIndex = i
                    let cmd = payload?["command"] as? [String]
                    let cmdText = cmd?.joined(separator: " ") ?? (payloadType == "apply_patch_approval_request" ? "修改文件" : "执行命令")
                    lastApprovalReason = cmdText
                    isTurnActive = true
                } else if payloadType == "task_complete" || payloadType == "turn_aborted" {
                    isTurnActive = false
                    sawTaskComplete = true
                    lastApprovalReason = nil
                } else if topType == "turn_context"
                    || payloadType == "task_started"
                    || payloadType == "item_started"
                    || payloadType == "function_call"
                    || payloadType == "custom_tool_call"
                    || payloadType == "function_call_output"
                    || payloadType == "custom_tool_call_output"
                    || payloadType == "reasoning"
                {
                    isTurnActive = true
                    sawTaskComplete = false
                }
            }

            if lastPrompt.hasPrefix("The following is the Codex") || firstPrompt.hasPrefix("The following is the Codex") {
                return nil
            }

            let taskTitle: String = {
                if lastPrompt.count >= 4 { return truncateTitle(lastPrompt, maxLen: 26) }
                if !firstPrompt.isEmpty { return truncateTitle(firstPrompt, maxLen: 26) }
                return "Codex 会话"
            }()

            let age = max(0, now.timeIntervalSince(modDate))
            let status: AgentStatus
            var detail = "工作中"
            var waitingReason: String?
            var isAuthPrompt = false

            if let reason = lastApprovalReason, age < 600 {
                status = .waiting
                detail = "需要授权"
                waitingReason = truncateTitle("\(taskTitle)：\(reason)", maxLen: 34)
                isAuthPrompt = true
            } else if isTurnActive && age < 300 {
                status = .running
                detail = "工作中"
            } else if sawTaskComplete {
                status = .done
                detail = "任务已完成"
            } else if age < 25 {
                status = .running
                detail = "工作中"
            } else {
                status = .idle
                detail = "空闲"
            }

            let sessionSuffix = String(name.suffix(12))
            let turnKey = lastTurnId.map { "codex-\($0)" } ?? "codex-u-\(promptCount)"

            return AgentSession(
                id: "sniff-codex-\(sessionSuffix)",
                agentName: "Codex",
                kind: .codex,
                status: status,
                title: taskTitle,
                detail: detail,
                updatedAt: modDate,
                runningStartedAt: nil,
                appBundleId: nil,
                isFromHook: false,
                turnKey: turnKey,
                waitingKey: status == .waiting ? "codex-w-\(waitingIndex)" : nil,
                waitingReason: waitingReason,
                isAuthPrompt: isAuthPrompt
            )
        }
    }

    private nonisolated static func extractCodexUserMessage(from line: String) -> String? {
        guard let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
        else { return nil }

        let topType = obj["type"] as? String ?? ""
        let payload = obj["payload"] as? [String: Any]
        let payloadType = payload?["type"] as? String ?? ""

        if topType == "event_msg" && payloadType == "user_message",
           let msg = payload?["message"] as? String
        {
            let cleaned = cleanUserRequestTitle(msg)
            return cleaned.isEmpty ? nil : cleaned
        }

        if topType == "response_item",
           (payload?["role"] as? String) == "user",
           let contentArr = payload?["content"] as? [[String: Any]]
        {
            for item in contentArr {
                if let text = item["text"] as? String {
                    let cleaned = cleanUserRequestTitle(text)
                    if !cleaned.isEmpty && !cleaned.hasPrefix("#") && !cleaned.hasPrefix("<") {
                        return cleaned
                    }
                }
            }
        }
        return nil
    }

    private nonisolated static func decodeHeadLines(_ data: Data, isTruncated: Bool) -> [String] {
        let slice: Data
        if isTruncated, let lastNL = data.lastIndex(of: 0x0A) {
            slice = data.subdata(in: 0..<lastNL)
        } else {
            slice = data
        }
        return String(decoding: slice, as: UTF8.self).components(separatedBy: .newlines)
    }

    private nonisolated static func decodeTailLines(_ data: Data, isTruncated: Bool) -> [String] {
        let slice: Data
        if isTruncated {
            guard let firstNL = data.firstIndex(of: 0x0A), firstNL + 1 < data.endIndex else {
                return []
            }
            slice = data.subdata(in: (firstNL + 1)..<data.endIndex)
        } else {
            slice = data
        }
        return String(decoding: slice, as: UTF8.self).components(separatedBy: .newlines)
    }

    private nonisolated static func cleanUserRequestTitle(_ raw: String) -> String {
        var text = raw
        if let range = text.range(of: "<ADDITIONAL_METADATA>") {
            text = String(text[..<range.lowerBound])
        }
        // Strip XML-like wrapper tags and @[Quote] markers
        text = text.replacingOccurrences(of: "<USER_REQUEST>", with: "")
        text = text.replacingOccurrences(of: "</USER_REQUEST>", with: "")
        text = text.replacingOccurrences(of: "@\\[Quote\\]", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[Attachment[^\\]]*\\]", with: "", options: .regularExpression)
        // Replace markdown links [label](url) -> label
        text = text.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
        // Collapse whitespace and newlines
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，。、：:,.!?！？"))
        text = text.trimmingCharacters(in: trimSet)
        return text
    }

    private nonisolated static func truncateTitle(_ text: String, maxLen: Int) -> String {
        if text.count <= maxLen { return text }
        return String(text.prefix(maxLen)) + "…"
    }

    private nonisolated static func cleanArgString(_ value: Any?) -> String? {
        guard var str = value as? String else { return nil }
        str = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if str.hasPrefix("\""), str.hasSuffix("\""), str.count >= 2 {
            str = String(str.dropFirst().dropLast())
        }
        str = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? nil : str
    }

    private nonisolated static func isTrueArg(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = cleanArgString(value)?.lowercased() {
            return s == "true" || s == "1"
        }
        return false
    }

    private nonisolated static func hasRequestFeedback(_ value: Any?) -> Bool {
        if let dict = value as? [String: Any] {
            return isTrueArg(dict["RequestFeedback"])
        }
        if let raw = value as? String {
            let lower = raw.lowercased()
            return lower.contains("requestfeedback\": true") || lower.contains("requestfeedback\":true")
        }
        return false
    }
}
