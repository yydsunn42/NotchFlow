import AppKit
import ApplicationServices
import Combine
import IOKit
import IOKit.hidsystem
import SwiftUI

enum PlaybackOrderMode: String, CaseIterable {
    case sequential
    case repeatAll
    case repeatOne
    case shuffle

    var systemImage: String {
        switch self {
        case .sequential: return "arrow.right.to.line"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .repeatAll: return "列表循环"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var isHighlighted: Bool {
        self != .sequential
    }

    var next: PlaybackOrderMode {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

struct NowPlayingTrack {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var elapsed: TimeInterval
    var isPlaying: Bool
    var artwork: NSImage?
    var accentColor: Color
    var bundleIdentifier: String?
    var appIcon: NSImage?
    var canSeek: Bool
    var sourceName: String

    func isEquivalent(to other: NowPlayingTrack) -> Bool {
        title == other.title
            && artist == other.artist
            && album == other.album
            && abs(duration - other.duration) < 0.05
            && abs(elapsed - other.elapsed) < 0.05
            && isPlaying == other.isPlaying
            && artwork === other.artwork
            && accentColor == other.accentColor
            && bundleIdentifier == other.bundleIdentifier
            && appIcon === other.appIcon
            && canSeek == other.canSeek
            && sourceName == other.sourceName
    }
}

private struct NetEaseAXSnapshot {
    let title: String?
    let artist: String?
    let isPlaying: Bool?
    let elapsed: TimeInterval?
    let duration: TimeInterval?
    let debugSummary: String
}

/// Sanctioned multi-provider media service:
/// 1. `media-control` CLI stream (if installed) for universal players
/// 2. Apple Music / Spotify native scripting bridge
/// 3. NetEase Cloud Music CEF Accessibility reader + IOHIDPostEvent hardware media keys + HD cover & LRC enrichment
@MainActor
final class MediaService: ObservableObject {
    @Published private(set) var track: NowPlayingTrack?
    @Published private(set) var needsMediaControlHint: Bool = false
    @Published private(set) var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published var showLyricsView: Bool = false
    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var activeLyricIndex: Int? = nil
    @Published private(set) var isLoadingMetadata: Bool = false
    private(set) var lastAXDebugSummary: String = ""
    @Published private(set) var copiedInstallHint: Bool = false
    @Published private(set) var playbackMode: PlaybackOrderMode = .sequential
    @Published var onlineMetadataEnabled = UserDefaults.standard.object(forKey: "onlineMetadataEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onlineMetadataEnabled, forKey: "onlineMetadataEnabled")
            enrichmentTask?.cancel()
            lastEnrichedKey = ""
            isLoadingMetadata = false
            if onlineMetadataEnabled, let track {
                triggerEnrichmentIfNeeded(title: track.title, artist: track.artist, needsArtwork: track.artwork == nil || track.artwork === track.appIcon)
            }
        }
    }
    @Published var neteaseOnlyMode: Bool = true {
        didSet {
            if neteaseOnlyMode {
                pollTimer?.invalidate()
                pollTimer = nil
                if let bid = track?.bundleIdentifier, bid != neteaseBundleID {
                    clearTrack()
                }
                startNetEaseWatchTimer()
                if neteaseApplication != nil {
                    syncNetEaseBackgroundPlayback(forceAX: true)
                }
            } else {
                neteaseWatchTimer?.invalidate()
                neteaseWatchTimer = nil
                if mediaControlPath == nil {
                    startFallbackPolling()
                } else {
                    refreshNativeNowPlaying()
                }
            }
        }
    }

    @Published var isDraggingSeek: Bool = false
    @Published var dragFraction: Double = 0

    var isMusicPanelVisible: Bool = false {
        didSet {
            guard isMusicPanelVisible != oldValue else { return }
            if isMusicPanelVisible {
                syncElapsedNow()
                startElapsedTick()
                if neteaseOnlyMode, neteaseApplication != nil, track?.isPlaying == true {
                    lastNetEaseAXInspectAt = .distantPast
                    syncNetEaseBackgroundPlayback(forceAX: true)
                }
            } else {
                elapsedTimer?.invalidate()
                elapsedTimer = nil
            }
        }
    }

    var activePlayingTrack: NowPlayingTrack? {
        guard let current = track, current.isPlaying else { return nil }
        return current
    }

    var hasActiveTrack: Bool {
        activePlayingTrack != nil
    }

    var currentLyricText: String? {
        guard let idx = activeLyricIndex, lyrics.indices.contains(idx) else { return nil }
        return lyrics[idx].text
    }

    var currentLyricTranslation: String? {
        guard let idx = activeLyricIndex, lyrics.indices.contains(idx) else { return nil }
        return lyrics[idx].translation
    }

    private let enricher = LyricsAndCoverService()
    private var lastEnrichedKey: String = ""
    private var enrichmentTask: Task<Void, Never>?

    private var mediaControlPath: String?
    private var streamProcess: Process?
    private var streamPipe: Pipe?
    private var streamBuffer = Data()
    private var lastStreamBundleID: String?

    private var pollTimer: Timer?
    private var elapsedTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var neteaseApplication: NSRunningApplication?
    private var neteaseWatchTimer: Timer?
    private var consecutiveNetEaseSilentTicks: Int = 0
    private var lastElapsedTick = Date()
    private var distributedObservers: [NSObjectProtocol] = []

    private var lastArtworkCacheKey: String = ""
    private var cachedArtwork: NSImage?
    private var cachedAccent: Color = Color(red: 0.78, green: 0.62, blue: 0.88)

    private var isInspectingNetEase = false
    private var isCheckingNetEaseAudio = false
    private var lastNetEaseAudioActive = false
    private var lastNetEaseAXInspectAt: Date = .distantPast
    private var configuredCEFPid: pid_t = 0
    private var lastNetEaseSnapshot: NetEaseAXSnapshot?

    private let neteaseBundleID = "com.netease.163music"
    private static var appIconCache: [String: NSImage] = [:]

    init() {
        mediaControlPath = Self.locateMediaControl()
        setupObservers()
        neteaseApplication = NSRunningApplication.runningApplications(withBundleIdentifier: neteaseBundleID).first
        start()
    }

    deinit {
        streamProcess?.terminate()
        enrichmentTask?.cancel()
    }

    func start() {
        if let path = mediaControlPath {
            needsMediaControlHint = false
            startMediaControlStream(binaryPath: path)
        } else if !neteaseOnlyMode {
            startFallbackPolling()
        } else {
            if neteaseApplication != nil {
                syncNetEaseBackgroundPlayback(forceAX: true)
            } else if needsMediaControlHint {
                needsMediaControlHint = false
            }
        }
        lastElapsedTick = Date()
        startNetEaseWatchTimer()
    }

    func stop() {
        enrichmentTask?.cancel()
        streamProcess?.terminate()
        streamProcess = nil
        pollTimer?.invalidate()
        pollTimer = nil
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        neteaseWatchTimer?.invalidate()
        neteaseWatchTimer = nil
        for obs in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        distributedObservers.removeAll()
        for obs in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        workspaceObservers.removeAll()
    }

    func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let opts = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        let trusted = AXIsProcessTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func launchOrFocusNetEase() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: neteaseBundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func clearTrack() {
        if track != nil { track = nil }
        if !lyrics.isEmpty { lyrics = [] }
        if activeLyricIndex != nil { activeLyricIndex = nil }
        lastEnrichedKey = ""
    }

    private func setTrackIfChanged(_ newTrack: NowPlayingTrack?) {
        switch (track, newTrack) {
        case (nil, nil):
            return
        case let (lhs?, rhs?) where lhs.isEquivalent(to: rhs):
            return
        default:
            track = newTrack
        }
    }

    func toggleLyricsView() {
        showLyricsView.toggle()
    }

    func cyclePlaybackMode() {
        let nextMode = playbackMode.next
        playbackMode = nextMode

        if isAppRunning("com.apple.Music") && track?.bundleIdentifier == "com.apple.Music" {
            switch nextMode {
            case .sequential:
                runAppleScript("tell application \"Music\" to set shuffle enabled to false\ntell application \"Music\" to set song repeat to off")
            case .repeatAll:
                runAppleScript("tell application \"Music\" to set shuffle enabled to false\ntell application \"Music\" to set song repeat to all")
            case .repeatOne:
                runAppleScript("tell application \"Music\" to set shuffle enabled to false\ntell application \"Music\" to set song repeat to one")
            case .shuffle:
                runAppleScript("tell application \"Music\" to set shuffle enabled to true\ntell application \"Music\" to set song repeat to all")
            }
            return
        }

        if isAppRunning("com.spotify.client") && track?.bundleIdentifier == "com.spotify.client" {
            switch nextMode {
            case .sequential:
                runAppleScript("tell application \"Spotify\" to set shuffling to false\ntell application \"Spotify\" to set repeating to false")
            case .repeatAll, .repeatOne:
                runAppleScript("tell application \"Spotify\" to set shuffling to false\ntell application \"Spotify\" to set repeating to true")
            case .shuffle:
                runAppleScript("tell application \"Spotify\" to set shuffling to true")
            }
            return
        }

        if isAppRunning(neteaseBundleID) && AXIsProcessTrusted() {
            let menuCandidates: [String]
            let buttonKeywords: [String]
            switch nextMode {
            case .shuffle:
                menuCandidates = ["随机播放", "Shuffle"]
                buttonKeywords = ["随机", "shuffle"]
            case .repeatOne:
                menuCandidates = ["单曲", "One"]
                buttonKeywords = ["单曲", "循环", "repeat"]
            case .repeatAll:
                menuCandidates = ["全部", "All", "循环播放", "Repeat"]
                buttonKeywords = ["循环", "列表循环", "repeat"]
            case .sequential:
                menuCandidates = ["关", "Off"]
                buttonKeywords = ["顺序", "循环", "repeat"]
            }
            _ = triggerNetEaseAXControl(menuTitles: menuCandidates, buttonKeywords: buttonKeywords)
        }
    }

    func copyMediaControlInstallCommand() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("brew install media-control", forType: .string)
        copiedInstallHint = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            self?.copiedInstallHint = false
        }
    }

    func debugSnapshot() -> [String: Any] {
        [
            "axTrusted": isAccessibilityTrusted,
            "neteaseRunning": isAppRunning(neteaseBundleID),
            "title": track?.title ?? "",
            "artist": track?.artist ?? "",
            "isPlaying": track?.isPlaying ?? false,
            "duration": track?.duration ?? 0,
            "elapsed": track?.elapsed ?? 0,
            "hasRealCover": (track?.artwork != nil && track?.artwork !== track?.appIcon),
            "lyricsCount": lyrics.count,
            "axDebug": lastAXDebugSummary
        ]
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        if let path = mediaControlPath, (!neteaseOnlyMode || lastStreamBundleID == neteaseBundleID) {
            runMediaControlCommand(path: path, args: ["toggle-play-pause"])
            return
        }
        if isAppRunning("com.apple.Music") && track?.bundleIdentifier == "com.apple.Music" {
            runAppleScript("tell application \"Music\" to playpause")
            refreshAfterDelay(0.2)
            return
        }
        if isAppRunning("com.spotify.client") && track?.bundleIdentifier == "com.spotify.client" {
            runAppleScript("tell application \"Spotify\" to playpause")
            refreshAfterDelay(0.2)
            return
        }
        if isAppRunning(neteaseBundleID) {
            if AXIsProcessTrusted() {
                if triggerNetEaseAXControl(
                    menuTitles: ["暂停", "播放", "播放/暂停", "Pause", "Play", "Play/Pause"],
                    buttonKeywords: ["暂停", "播放", "pause", "play"]
                ) {
                    applyOptimisticTogglePlay()
                    refreshAfterDelay(0.3)
                    return
                }
            }
            // Hardware media key fallback (works even if menu/AX items aren't exposed)
            sendMediaKey(16) // NX_KEYTYPE_PLAY
            applyOptimisticTogglePlay()
            refreshAfterDelay(0.35)
            return
        }
        sendMediaKey(16)
        applyOptimisticTogglePlay()
    }

    func nextTrack() {
        if let path = mediaControlPath, (!neteaseOnlyMode || lastStreamBundleID == neteaseBundleID) {
            runMediaControlCommand(path: path, args: ["next-track"])
            return
        }
        if isAppRunning("com.apple.Music") && track?.bundleIdentifier == "com.apple.Music" {
            runAppleScript("tell application \"Music\" to next track")
            refreshAfterDelay(0.25)
            return
        }
        if isAppRunning("com.spotify.client") && track?.bundleIdentifier == "com.spotify.client" {
            runAppleScript("tell application \"Spotify\" to next track")
            refreshAfterDelay(0.25)
            return
        }
        if isAppRunning(neteaseBundleID) {
            if AXIsProcessTrusted() {
                if triggerNetEaseAXControl(
                    menuTitles: ["下一个", "下一首", "Next"],
                    buttonKeywords: ["下一首", "下一个", "next"]
                ) {
                    applyOptimisticTrackSwitch()
                    refreshAfterDelay(0.45)
                    return
                }
            }
            sendMediaKey(19) // NX_KEYTYPE_FAST (MacBook F9 Next)
            applyOptimisticTrackSwitch()
            refreshAfterDelay(0.45)
            return
        }
        sendMediaKey(19)
    }

    func previousTrack() {
        if let path = mediaControlPath, (!neteaseOnlyMode || lastStreamBundleID == neteaseBundleID) {
            runMediaControlCommand(path: path, args: ["previous-track"])
            return
        }
        if isAppRunning("com.apple.Music") && track?.bundleIdentifier == "com.apple.Music" {
            runAppleScript("tell application \"Music\" to previous track")
            refreshAfterDelay(0.25)
            return
        }
        if isAppRunning("com.spotify.client") && track?.bundleIdentifier == "com.spotify.client" {
            runAppleScript("tell application \"Spotify\" to previous track")
            refreshAfterDelay(0.25)
            return
        }
        if isAppRunning(neteaseBundleID) {
            if AXIsProcessTrusted() {
                if triggerNetEaseAXControl(
                    menuTitles: ["上一个", "上一首", "Previous"],
                    buttonKeywords: ["上一首", "上一个", "prev", "previous"]
                ) {
                    applyOptimisticTrackSwitch()
                    refreshAfterDelay(0.45)
                    return
                }
            }
            sendMediaKey(20) // NX_KEYTYPE_REWIND (MacBook F7 Previous)
            applyOptimisticTrackSwitch()
            refreshAfterDelay(0.45)
            return
        }
        sendMediaKey(20)
    }

    private func applyOptimisticTogglePlay() {
        if var t = track {
            t.isPlaying.toggle()
            track = t
            lastElapsedTick = Date()
        }
    }

    private func applyOptimisticTrackSwitch() {
        if var t = track {
            t.elapsed = 0
            t.isPlaying = true
            track = t
            lastElapsedTick = Date()
        }
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, seconds)
        if let path = mediaControlPath, (!neteaseOnlyMode || lastStreamBundleID == neteaseBundleID) {
            runMediaControlCommand(path: path, args: ["seek", String(format: "%.1f", clamped)])
        } else if isAppRunning("com.apple.Music") && track?.bundleIdentifier == "com.apple.Music" {
            runAppleScript("tell application \"Music\" to set player position to \(Int(clamped))")
        } else if isAppRunning("com.spotify.client") && track?.bundleIdentifier == "com.spotify.client" {
            runAppleScript("tell application \"Spotify\" to set player position to \(Int(clamped))")
        }
        if var current = track {
            current.elapsed = min(clamped, max(current.duration, clamped))
            track = current
            lastElapsedTick = Date()
            updateActiveLyricIndex(for: current.elapsed)
        }
    }

    func openPlayerApp() {
        if let bundleID = track?.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - Provider 1: media-control CLI

    private static func locateMediaControl() -> String? {
        let candidates = [
            "/opt/homebrew/bin/media-control",
            "/usr/local/bin/media-control",
            "/usr/bin/media-control"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func startMediaControlStream(binaryPath: String) {
        streamProcess?.terminate()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["stream"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in
                self?.consumeStreamData(data)
            }
        }

        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.streamProcess === process else { return }
                self.streamPipe?.fileHandleForReading.readabilityHandler = nil
                self.startFallbackPolling()
            }
        }

        do {
            try process.run()
            self.streamProcess = process
            self.streamPipe = pipe
        } catch {
            startFallbackPolling()
        }
    }

    private func consumeStreamData(_ data: Data) {
        streamBuffer.append(data)
        while let newlineIndex = streamBuffer.firstIndex(of: 0x0A) {
            let lineData = streamBuffer.subdata(in: 0..<newlineIndex)
            streamBuffer.removeSubrange(0...newlineIndex)
            guard !lineData.isEmpty else { continue }
            parseMediaControlJSON(lineData)
        }
    }

    private func parseMediaControlJSON(_ data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let payload = (root["payload"] as? [String: Any]) ?? root

        if payload.isEmpty && root["diff"] == nil {
            lastStreamBundleID = nil
            if neteaseOnlyMode && isAppRunning(neteaseBundleID) {
                syncNetEaseBackgroundPlayback()
            } else {
                clearTrack()
            }
            return
        }

        if let explicitBundleID = payload["bundleIdentifier"] as? String, !explicitBundleID.isEmpty {
            lastStreamBundleID = explicitBundleID
        }
        let bundleID = lastStreamBundleID

        if neteaseOnlyMode {
            guard isAppRunning(neteaseBundleID) else {
                clearTrack()
                return
            }
            guard bundleID == neteaseBundleID else {
                // Another app (e.g. browser video) hijacked macOS Now Playing;
                // keep NetEase track state via Core Audio / AX rather than clearing it.
                syncNetEaseBackgroundPlayback()
                return
            }
        }

        let title = (payload["title"] as? String) ?? track?.title ?? ""
        if title.isEmpty {
            if payload["playing"] as? Bool == false {
                clearTrack()
            }
            return
        }

        let artist = (payload["artist"] as? String) ?? track?.artist ?? ""
        let album = (payload["album"] as? String) ?? track?.album ?? ""
        let duration = (payload["duration"] as? Double) ?? track?.duration ?? 0
        let elapsed = (payload["elapsedTime"] as? Double) ?? track?.elapsed ?? 0
        let playing = (payload["playing"] as? Bool) ?? track?.isPlaying ?? false
        if bundleID == neteaseBundleID && playing {
            consecutiveNetEaseSilentTicks = 0
        }

        var artwork = track?.artwork
        var accent = track?.accentColor ?? cachedAccent
        var hasCustomArt = false
        if let b64 = payload["artworkData"] as? String,
           let imgData = Data(base64Encoded: b64),
           let img = NSImage(data: imgData)
        {
            artwork = img
            accent = Self.dominantAccent(of: img)
            hasCustomArt = true
        }

        let icon = bundleID.flatMap { Self.appIcon(for: $0) }
        if artwork == nil {
            artwork = icon
        }

        setTrackIfChanged(NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            elapsed: elapsed,
            isPlaying: playing,
            artwork: artwork,
            accentColor: accent,
            bundleIdentifier: bundleID,
            appIcon: icon,
            canSeek: duration > 0,
            sourceName: Self.displayName(for: bundleID)
        ))
        lastElapsedTick = Date()
        updateActiveLyricIndex(for: elapsed)
        triggerEnrichmentIfNeeded(title: title, artist: artist, needsArtwork: !hasCustomArt)
    }

    private func runMediaControlCommand(path: String, args: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        }
    }

    // MARK: - Provider 2 & 3: Apple Music, Spotify & NetEase CEF Inspector

    private func setupObservers() {
        let dnc = DistributedNotificationCenter.default()
        let names = [
            Notification.Name("com.apple.Music.playerInfo"),
            Notification.Name("com.spotify.client.PlaybackStateChanged")
        ]
        for name in names {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshNativeNowPlaying()
                }
            }
            distributedObservers.append(obs)
        }

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == "com.netease.163music" else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.neteaseApplication = NSRunningApplication.runningApplications(withBundleIdentifier: self.neteaseBundleID).first
                    self.startNetEaseWatchTimer()
                    if self.neteaseApplication == nil {
                        self.lastNetEaseSnapshot = nil
                        self.lastNetEaseAudioActive = false
                        self.lastNetEaseAXInspectAt = .distantPast
                        self.consecutiveNetEaseSilentTicks = 0
                        if self.needsMediaControlHint { self.needsMediaControlHint = false }
                        if self.neteaseOnlyMode || self.track?.bundleIdentifier == self.neteaseBundleID { self.clearTrack() }
                    } else if self.neteaseOnlyMode {
                        self.syncNetEaseBackgroundPlayback(forceAX: true)
                    } else {
                        self.refreshNativeNowPlaying()
                    }
                }
            }
            workspaceObservers.append(observer)
        }
    }

    private func startFallbackPolling() {
        guard !neteaseOnlyMode, pollTimer == nil else { return }
        refreshNativeNowPlaying()
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNativeNowPlaying()
            }
        }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func refreshAfterDelay(_ delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if self.neteaseOnlyMode {
                self.syncNetEaseBackgroundPlayback(forceAX: true)
            } else {
                self.refreshNativeNowPlaying()
            }
        }
    }

    private func refreshNativeNowPlaying() {
        if mediaControlPath == nil, let foundPath = Self.locateMediaControl() {
            mediaControlPath = foundPath
            if needsMediaControlHint { needsMediaControlHint = false }
            pollTimer?.invalidate()
            pollTimer = nil
            startMediaControlStream(binaryPath: foundPath)
            return
        }

        let trusted = AXIsProcessTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }

        if !neteaseOnlyMode {
            if isAppRunning("com.apple.Music"), let musicTrack = queryAppleMusic() {
                if needsMediaControlHint { needsMediaControlHint = false }
                setTrackIfChanged(musicTrack)
                lastElapsedTick = Date()
                updateActiveLyricIndex(for: musicTrack.elapsed)
                triggerEnrichmentIfNeeded(
                    title: musicTrack.title,
                    artist: musicTrack.artist,
                    needsArtwork: musicTrack.artwork === musicTrack.appIcon || musicTrack.artwork == nil
                )
                return
            }
            if isAppRunning("com.spotify.client"), let spotifyTrack = querySpotify() {
                if needsMediaControlHint { needsMediaControlHint = false }
                setTrackIfChanged(spotifyTrack)
                lastElapsedTick = Date()
                updateActiveLyricIndex(for: spotifyTrack.elapsed)
                triggerEnrichmentIfNeeded(
                    title: spotifyTrack.title,
                    artist: spotifyTrack.artist,
                    needsArtwork: true
                )
                return
            }
        }
        if let neteaseApp = runningNetEaseApp() {
            if !needsMediaControlHint { needsMediaControlHint = true }
            let currentTrack = buildNetEaseTrack(from: lastNetEaseSnapshot, audioActive: lastNetEaseAudioActive)
            setTrackIfChanged(currentTrack)
            inspectNetEaseAsync(pid: neteaseApp.processIdentifier, audioActive: nil)
            return
        }
        if needsMediaControlHint { needsMediaControlHint = false }
        if track != nil || !lyrics.isEmpty || activeLyricIndex != nil { clearTrack() }
        lastEnrichedKey = ""
        lastNetEaseSnapshot = nil
    }

    private func startNetEaseWatchTimer() {
        neteaseWatchTimer?.invalidate()
        neteaseWatchTimer = nil
        guard neteaseOnlyMode, neteaseApplication != nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncNetEaseBackgroundPlayback()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        neteaseWatchTimer = timer
    }

    private func syncNetEaseBackgroundPlayback(forceAX: Bool = false) {
        guard neteaseOnlyMode else { return }
        let trusted = AXIsProcessTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }

        guard let neteaseApp = runningNetEaseApp() else {
            if needsMediaControlHint { needsMediaControlHint = false }
            if track != nil {
                clearTrack()
            }
            lastNetEaseSnapshot = nil
            lastNetEaseAudioActive = false
            consecutiveNetEaseSilentTicks = 0
            return
        }

        if mediaControlPath == nil, !needsMediaControlHint {
            needsMediaControlHint = true
        }

        let streamIsNetEase = (mediaControlPath != nil && lastStreamBundleID == neteaseBundleID)
        if streamIsNetEase {
            if track?.isPlaying == true {
                consecutiveNetEaseSilentTicks = 0
            }
            return
        }

        guard !isCheckingNetEaseAudio else { return }
        isCheckingNetEaseAudio = true
        let bundleID = neteaseBundleID
        let pid = neteaseApp.processIdentifier

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let audioOutputting = PerAppAudioMixerService.isBundleOutputtingAudio(bundleID)
            Task { @MainActor in
                guard let self else { return }
                self.isCheckingNetEaseAudio = false
                self.lastNetEaseAudioActive = audioOutputting
                guard self.neteaseOnlyMode, self.runningNetEaseApp()?.processIdentifier == pid else { return }

                if audioOutputting {
                    self.consecutiveNetEaseSilentTicks = 0
                    if var current = self.track, current.bundleIdentifier == self.neteaseBundleID {
                        if !current.isPlaying {
                            current.isPlaying = true
                            self.setTrackIfChanged(current)
                            self.lastElapsedTick = Date()
                        }
                    } else {
                        self.setTrackIfChanged(self.buildNetEaseTrack(from: self.lastNetEaseSnapshot, audioActive: true, fallbackPlaying: true))
                        self.lastElapsedTick = Date()
                    }

                    let hasKnownTrack = (self.track?.bundleIdentifier == self.neteaseBundleID && self.track?.title != "网易云音乐")
                    let axInterval: TimeInterval = (self.isMusicPanelVisible || !hasKnownTrack) ? 2.5 : 9.0
                    let shouldInspectAX = forceAX || Date().timeIntervalSince(self.lastNetEaseAXInspectAt) >= axInterval
                    if shouldInspectAX {
                        self.inspectNetEaseAsync(pid: pid, audioActive: true)
                    }
                } else {
                    self.consecutiveNetEaseSilentTicks += 1
                    let axConfirmedPaused = (self.lastNetEaseSnapshot?.isPlaying == false)
                    let isConfirmedPaused = (self.consecutiveNetEaseSilentTicks >= 2 || axConfirmedPaused)
                    if isConfirmedPaused {
                        if var current = self.track, current.bundleIdentifier == self.neteaseBundleID, current.isPlaying {
                            current.isPlaying = false
                            self.setTrackIfChanged(current)
                        }
                        // Confirmed paused: stop 450-node AX BFS until audio resumes or user explicitly triggers a refresh
                        if forceAX && self.isAccessibilityTrusted {
                            self.inspectNetEaseAsync(pid: pid, audioActive: false)
                        }
                    } else if self.isAccessibilityTrusted && (forceAX || self.track?.isPlaying == true) {
                        self.inspectNetEaseAsync(pid: pid, audioActive: false)
                    }
                }
            }
        }
    }

    private func runningNetEaseApp() -> NSRunningApplication? {
        neteaseApplication
    }

    private func inspectNetEaseAsync(pid: pid_t, audioActive: Bool? = nil) {
        guard !isInspectingNetEase else { return }
        guard AXIsProcessTrusted() else {
            lastAXDebugSummary = "AXIsProcessTrusted=false"
            return
        }

        isInspectingNetEase = true
        lastNetEaseAXInspectAt = Date()
        let shouldSetCEF = (configuredCEFPid != pid)
        if shouldSetCEF { configuredCEFPid = pid }
        let bundleID = neteaseBundleID

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snap = Self.inspectNetEaseAX(pid: pid, enableCEF: shouldSetCEF)
            let resolvedAudioActive = audioActive ?? PerAppAudioMixerService.isBundleOutputtingAudio(bundleID)
            Task { @MainActor in
                guard let self else { return }
                self.isInspectingNetEase = false
                self.lastNetEaseAudioActive = resolvedAudioActive
                self.lastAXDebugSummary = snap.debugSummary
                self.lastNetEaseSnapshot = snap

                guard self.runningNetEaseApp() != nil else { return }
                let updated = self.buildNetEaseTrack(from: snap, audioActive: resolvedAudioActive)
                self.setTrackIfChanged(updated)
                self.lastElapsedTick = Date()
                self.updateActiveLyricIndex(for: updated.elapsed)

                if updated.title != "网易云音乐" {
                    let needsArt = updated.artwork == nil || updated.artwork === updated.appIcon
                    self.triggerEnrichmentIfNeeded(
                        title: updated.title,
                        artist: updated.artist,
                        needsArtwork: needsArt
                    )
                }
            }
        }
    }

    private func buildNetEaseTrack(from snap: NetEaseAXSnapshot?, audioActive: Bool, fallbackPlaying: Bool? = nil) -> NowPlayingTrack {
        let icon = Self.appIcon(for: neteaseBundleID)
        let existingValid = (track?.bundleIdentifier == neteaseBundleID && track?.title != "网易云音乐") ? track : nil
        let title = snap?.title ?? existingValid?.title ?? "网易云音乐"
        let artist: String = {
            if let a = snap?.artist, !a.isEmpty { return a }
            if let ea = existingValid?.artist, !ea.isEmpty { return ea }
            if title != "网易云音乐" { return "网易云音乐" }
            return isAccessibilityTrusted ? "播放歌曲后将自动识别封面与歌词" : "请先在「设备控制和数据访问」中授权 NotchFlow"
        }()

        let playing = fallbackPlaying ?? (audioActive ? true : (snap?.isPlaying ?? false))

        let sameSong = (track?.bundleIdentifier == neteaseBundleID)
            && (track?.title == title)
            && (track?.artist == artist)
            && title != "网易云音乐"

        let preservedArtwork = sameSong ? (track?.artwork ?? icon) : icon
        let preservedAccent = sameSong ? (track?.accentColor ?? Color(red: 0.90, green: 0.22, blue: 0.22)) : Color(red: 0.90, green: 0.22, blue: 0.22)
        let duration = snap?.duration ?? (sameSong ? (track?.duration ?? 0) : 0)
        let elapsed = snap?.elapsed ?? (sameSong ? (track?.elapsed ?? 0) : 0)

        if !sameSong && title != "网易云音乐" {
            lyrics = []
            activeLyricIndex = nil
        }

        return NowPlayingTrack(
            title: title,
            artist: artist,
            album: "",
            duration: duration,
            elapsed: elapsed,
            isPlaying: playing,
            artwork: preservedArtwork,
            accentColor: preservedAccent,
            bundleIdentifier: neteaseBundleID,
            appIcon: icon,
            canSeek: false,
            sourceName: "网易云音乐"
        )
    }

    // MARK: - NetEase AXUIElement Deep Inspector & Controls

    private nonisolated static func inspectNetEaseAX(pid: pid_t, enableCEF: Bool) -> NetEaseAXSnapshot {
        autoreleasepool {
            performInspectNetEaseAX(pid: pid, enableCEF: enableCEF)
        }
    }

    private nonisolated static func performInspectNetEaseAX(pid: pid_t, enableCEF: Bool) -> NetEaseAXSnapshot {
        let axApp = AXUIElementCreateApplication(pid)
        if enableCEF {
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }

        var debugParts: [String] = []
        var menuPlaying: Bool?
        if let menuTitle = readControlMenuPlayState(axApp: axApp) {
            debugParts.append("menu=\(menuTitle)")
            if menuTitle == "暂停" || menuTitle.lowercased() == "pause" {
                menuPlaying = true
            } else if menuTitle == "播放" || menuTitle.lowercased() == "play" {
                menuPlaying = false
            }
        }

        var winRef: CFTypeRef?
        let wErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winRef)
        let windows = (winRef as? [AXUIElement]) ?? []
        debugParts.append("wins=\(windows.count)(err:\(wErr.rawValue))")

        // First check non-default window titles
        let ignoredTitles: Set<String> = [
            "网易云音乐", "NeteaseMusic", "迷你播放器", "MiniPlayer", "桌面歌词", "Lyrics", ""
        ]
        for win in windows {
            if let wt = axString(win, kAXTitleAttribute as CFString), !ignoredTitles.contains(wt) {
                let split = splitTrackTitle(wt)
                debugParts.append("winTitle=\(wt)")
                return NetEaseAXSnapshot(
                    title: split.title,
                    artist: split.artist,
                    isPlaying: menuPlaying,
                    elapsed: nil,
                    duration: nil,
                    debugSummary: debugParts.joined(separator: " | ")
                )
            }
        }

        // Cross-Space fallback via CGWindowListCopyWindowInfo
        if let cgList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] {
            for info in cgList {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { continue }
                if let name = info[kCGWindowName as String] as? String {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !ignoredTitles.contains(trimmed) {
                        let split = splitTrackTitle(trimmed)
                        debugParts.append("cgTitle=\(trimmed)")
                        return NetEaseAXSnapshot(
                            title: split.title,
                            artist: split.artist,
                            isPlaying: menuPlaying,
                            elapsed: nil,
                            duration: nil,
                            debugSummary: debugParts.joined(separator: " | ")
                        )
                    }
                }
            }
        }

        // Pick main/largest window for CEF bottom player bar traversal
        guard let mainWin = selectMainWindow(from: windows) else {
            return NetEaseAXSnapshot(
                title: nil,
                artist: nil,
                isPlaying: menuPlaying,
                elapsed: nil,
                duration: nil,
                debugSummary: debugParts.joined(separator: " | ")
            )
        }

        let winFrame = axFrame(mainWin) ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
        let bottomThresholdY = winFrame.maxY - 125
        let leftMaxX = winFrame.minX + min(420, winFrame.width * 0.45)

        var bottomTexts: [(x: CGFloat, y: CGFloat, text: String)] = []
        var allTexts: [String] = []
        var timeCandidates: [(x: CGFloat, sec: TimeInterval)] = []
        var buttonPlayState: Bool?

        // Bounded BFS across AX tree (up to 450 nodes)
        var queue: [(el: AXUIElement, depth: Int)] = [(mainWin, 0)]
        var visited = 0
        var idx = 0

        while idx < queue.count && visited < 450 {
            let current = queue[idx]
            idx += 1
            visited += 1

            let role = axString(current.el, kAXRoleAttribute as CFString) ?? ""
            let frame = axFrame(current.el)
            let titleAttr = axString(current.el, kAXTitleAttribute as CFString)
            let valueAttr = axString(current.el, kAXValueAttribute as CFString)
            let descAttr = axString(current.el, kAXDescriptionAttribute as CFString)
            let label = [titleAttr, valueAttr, descAttr]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }

            let inBottomBar = frame.map { $0.midY >= bottomThresholdY && $0.midY <= winFrame.maxY + 20 } ?? false

            if role == (kAXButtonRole as String), let l = label {
                let lower = l.lowercased()
                if inBottomBar || lower == "播放" || lower == "暂停" || lower == "play" || lower == "pause" {
                    if lower.contains("暂停") || lower == "pause" {
                        buttonPlayState = true
                    } else if lower == "播放" || lower == "play" {
                        buttonPlayState = false
                    }
                }
            }

            if (role == (kAXStaticTextRole as String) || role == "AXLink" || role == (kAXButtonRole as String)),
               let text = label, text.count <= 120
            {
                if let sec = parseTimestamp(text) {
                    timeCandidates.append((x: frame?.minX ?? 0, sec: sec))
                } else if !isNoiseLabel(text) {
                    if inBottomBar, let f = frame, f.midX <= leftMaxX {
                        bottomTexts.append((x: f.minX, y: f.minY, text: text))
                    } else if allTexts.count < 24 {
                        allTexts.append(text)
                    }
                }
            }

            if current.depth < 14 {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(current.el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement]
                {
                    for child in children {
                        queue.append((child, current.depth + 1))
                    }
                }
            }
        }

        let sortedBottom = bottomTexts
            .sorted { abs($0.y - $1.y) > 4 ? $0.y < $1.y : $0.x < $1.x }
            .map(\.text)

        var uniqueBottom: [String] = []
        for t in sortedBottom where !uniqueBottom.contains(t) {
            uniqueBottom.append(t)
        }

        var trackTitle: String?
        var trackArtist: String?
        if let first = uniqueBottom.first {
            let split = splitTrackTitle(first)
            if !split.artist.isEmpty {
                trackTitle = split.title
                trackArtist = split.artist
            } else {
                trackTitle = first
                if uniqueBottom.count >= 2 {
                    trackArtist = uniqueBottom[1]
                }
            }
        }

        let sortedTimes = timeCandidates.sorted { $0.x < $1.x }
        let elapsed = sortedTimes.first?.sec
        let duration = sortedTimes.count >= 2 ? sortedTimes.last?.sec : nil

        debugParts.append("bfs=\(visited)")
        debugParts.append("bottom=\(uniqueBottom.prefix(4).joined(separator: ","))")
        if !allTexts.isEmpty && uniqueBottom.isEmpty {
            debugParts.append("sample=\(allTexts.prefix(6).joined(separator: ","))")
        }

        return NetEaseAXSnapshot(
            title: trackTitle,
            artist: trackArtist,
            isPlaying: buttonPlayState ?? menuPlaying,
            elapsed: elapsed,
            duration: duration,
            debugSummary: debugParts.joined(separator: " | ")
        )
    }

    private func triggerNetEaseAXControl(menuTitles: [String], buttonKeywords: [String]) -> Bool {
        guard let axApp = neteaseAXApplication() else { return false }

        // 1. Try native Cocoa menu bar item
        let items = Self.controlMenuItems(axApp: axApp)
        for item in items {
            if let title = Self.axString(item, kAXTitleAttribute as CFString), menuTitles.contains(title) {
                if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                    return true
                }
            }
        }

        // 2. Try CEF bottom player bar AXButton
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winRef) == .success,
              let windows = winRef as? [AXUIElement],
              let mainWin = Self.selectMainWindow(from: windows)
        else { return false }

        var queue: [(el: AXUIElement, depth: Int)] = [(mainWin, 0)]
        var visited = 0
        var idx = 0
        while idx < queue.count && visited < 400 {
            let cur = queue[idx]
            idx += 1
            visited += 1
            let role = Self.axString(cur.el, kAXRoleAttribute as CFString) ?? ""
            if role == (kAXButtonRole as String) {
                let candidate = [
                    Self.axString(cur.el, kAXTitleAttribute as CFString),
                    Self.axString(cur.el, kAXDescriptionAttribute as CFString)
                ].compactMap { $0?.lowercased() }.joined(separator: " ")

                if buttonKeywords.contains(where: { candidate.contains($0) }) {
                    if AXUIElementPerformAction(cur.el, kAXPressAction as CFString) == .success {
                        return true
                    }
                }
            }
            if cur.depth < 14 {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(cur.el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement]
                {
                    for child in children {
                        queue.append((child, cur.depth + 1))
                    }
                }
            }
        }
        return false
    }

    private func neteaseAXApplication() -> AXUIElement? {
        guard let app = runningNetEaseApp() else { return nil }
        return AXUIElementCreateApplication(app.processIdentifier)
    }

    private nonisolated static func controlMenuItems(axApp: AXUIElement) -> [AXUIElement] {
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = menuBarRef
        else { return [] }

        var topItemsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &topItemsRef) == .success,
              let topItems = topItemsRef as? [AXUIElement]
        else { return [] }

        for item in topItems {
            let title = axString(item, kAXTitleAttribute as CFString) ?? ""
            if title == "控制" || title == "Controls" {
                var subRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subRef) == .success,
                   let subMenus = subRef as? [AXUIElement],
                   let controlMenu = subMenus.first
                {
                    var itemsRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(controlMenu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                       let items = itemsRef as? [AXUIElement]
                    {
                        return items
                    }
                }
            }
        }
        return []
    }

    private nonisolated static func readControlMenuPlayState(axApp: AXUIElement) -> String? {
        for item in controlMenuItems(axApp: axApp) {
            if let title = axString(item, kAXTitleAttribute as CFString),
               ["暂停", "播放", "播放/暂停", "Pause", "Play", "Play/Pause"].contains(title)
            {
                return title
            }
        }
        return nil
    }

    private nonisolated static func selectMainWindow(from windows: [AXUIElement]) -> AXUIElement? {
        var best: AXUIElement?
        var bestArea: CGFloat = 0
        for win in windows {
            let frame = axFrame(win) ?? .zero
            let area = frame.width * frame.height
            if area > bestArea {
                bestArea = area
                best = win
            }
        }
        return best ?? windows.first
    }

    private nonisolated static func axString(_ el: AXUIElement, _ attr: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success,
              let str = ref as? String
        else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func axFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef,
              let sVal = sizeRef
        else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
        else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    private nonisolated static func parseTimestamp(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":")
        guard parts.count == 2,
              let m = Int(parts[0]),
              let s = Int(parts[1]),
              s >= 0 && s < 60
        else { return nil }
        return TimeInterval(m * 60 + s)
    }

    private nonisolated static func isNoiseLabel(_ text: String) -> Bool {
        let noise: Set<String> = [
            "标准", "极高", "无损", "Hi-Res", "VIP", "SQ", "HQ", "词",
            "播放列表", "心动模式", "喜欢", "取消喜欢", "桌面歌词", "音量",
            "静音", "播放", "暂停", "上一首", "下一首", "关闭", "最小化"
        ]
        if noise.contains(text) { return true }
        if text.allSatisfy({ $0.isNumber || $0 == ":" || $0 == "/" || $0 == "%" }) { return true }
        return false
    }

    private nonisolated static func splitTrackTitle(_ raw: String) -> (title: String, artist: String) {
        for sep in [" - ", " – ", " — "] {
            let parts = raw.components(separatedBy: sep)
            if parts.count >= 2 {
                let song = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let singer = parts.dropFirst().joined(separator: sep).trimmingCharacters(in: .whitespacesAndNewlines)
                if !song.isEmpty {
                    return (song, singer)
                }
            }
        }
        return (raw, "")
    }

    // MARK: - Native Apple Music & Spotify

    private func queryAppleMusic() -> NowPlayingTrack? {
        let script = """
        tell application "Music"
            if player state is stopped then return "STOPPED"
            set pState to (player state is playing)
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tDur to duration of current track
            set tPos to player position
            return (pState as string) & "|||" & tName & "|||" & tArtist & "|||" & tAlbum & "|||" & (tDur as string) & "|||" & (tPos as string)
        end tell
        """
        guard let output = runAppleScriptOutput(script), output != "STOPPED" else { return nil }
        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }
        let playing = parts[0] == "true"
        let title = parts[1]
        let artist = parts[2]
        let album = parts[3]
        let duration = Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0
        let elapsed = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0

        let icon = Self.appIcon(for: "com.apple.Music")
        let cacheKey = "music|\(title)|\(artist)|\(album)"
        if cacheKey != lastArtworkCacheKey {
            lastArtworkCacheKey = cacheKey
            cachedArtwork = fetchAppleMusicArtwork() ?? icon
            if let img = cachedArtwork {
                cachedAccent = Self.dominantAccent(of: img)
            }
        }

        return NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            elapsed: elapsed,
            isPlaying: playing,
            artwork: cachedArtwork,
            accentColor: cachedAccent,
            bundleIdentifier: "com.apple.Music",
            appIcon: icon,
            canSeek: true,
            sourceName: "Apple Music"
        )
    }

    private func fetchAppleMusicArtwork() -> NSImage? {
        let script = """
        tell application "Music"
            if exists artworks of current track then
                return raw data of artwork 1 of current track
            end if
        end tell
        """
        var err: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else { return nil }
        let descriptor = appleScript.executeAndReturnError(&err)
        if err == nil {
            return NSImage(data: descriptor.data)
        }
        return nil
    }

    private func querySpotify() -> NowPlayingTrack? {
        let script = """
        tell application "Spotify"
            if player state is stopped then return "STOPPED"
            set pState to (player state is playing)
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tDur to (duration of current track) / 1000
            set tPos to player position
            return (pState as string) & "|||" & tName & "|||" & tArtist & "|||" & tAlbum & "|||" & (tDur as string) & "|||" & (tPos as string)
        end tell
        """
        guard let output = runAppleScriptOutput(script), output != "STOPPED" else { return nil }
        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }
        let title = parts[1]
        let artist = parts[2]
        let icon = Self.appIcon(for: "com.spotify.client")

        let sameTrack = track?.title == title && track?.artist == artist
        let art = (sameTrack ? track?.artwork : nil) ?? icon
        let accent = (sameTrack ? track?.accentColor : nil) ?? Color(red: 0.18, green: 0.84, blue: 0.45)

        return NowPlayingTrack(
            title: title,
            artist: artist,
            album: parts[3],
            duration: Double(parts[4]) ?? 0,
            elapsed: Double(parts[5]) ?? 0,
            isPlaying: parts[0] == "true",
            artwork: art,
            accentColor: accent,
            bundleIdentifier: "com.spotify.client",
            appIcon: icon,
            canSeek: true,
            sourceName: "Spotify"
        )
    }

    // MARK: - Cover & Lyrics Enrichment

    private func triggerEnrichmentIfNeeded(title: String, artist: String, needsArtwork: Bool) {
        guard onlineMetadataEnabled else { return }
        let key = "\(title.lowercased())|\(artist.lowercased())"
        if key == lastEnrichedKey {
            if !needsArtwork || (track?.artwork != nil && track?.artwork !== track?.appIcon) {
                return
            }
        }
        lastEnrichedKey = key
        enrichmentTask?.cancel()

        if let cached = enricher.cachedMetadata(title: title, artist: artist),
           (!needsArtwork || cached.artwork != nil)
        {
            applyEnrichedMetadata(cached, expectedKey: key)
            return
        }

        isLoadingMetadata = true
        enrichmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.enricher.fetchMetadata(
                title: title,
                artist: artist,
                needsArtwork: needsArtwork
            )
            guard !Task.isCancelled else { return }
            self.isLoadingMetadata = false
            self.applyEnrichedMetadata(result, expectedKey: key)
        }
    }

    private func applyEnrichedMetadata(_ meta: EnrichedTrackMetadata, expectedKey: String) {
        guard var current = track else { return }
        let currentKey = "\(current.title.lowercased())|\(current.artist.lowercased())"
        guard currentKey == expectedKey else { return }

        if let art = meta.artwork {
            current.artwork = art
            current.accentColor = Self.dominantAccent(of: art)
        }
        if current.duration <= 0, let dur = meta.duration, dur > 0 {
            current.duration = dur
        }
        track = current

        if !meta.lyrics.isEmpty {
            lyrics = meta.lyrics
            updateActiveLyricIndex(for: current.elapsed)
        }
    }

    private func updateActiveLyricIndex(for elapsed: TimeInterval) {
        let nextIdx = LyricsAndCoverService.activeIndex(in: lyrics, at: elapsed)
        if activeLyricIndex != nextIdx {
            activeLyricIndex = nextIdx
        }
    }

    // MARK: - Hardware Media Keys via IOKit IOHIDPostEvent

    private func sendMediaKey(_ keyCode: Int32) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else {
            return
        }
        defer { IOServiceClose(connect) }

        func post(down: Bool) {
            var event = NXEventData()
            event.compound.subType = Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS)
            let flags: Int32 = down ? 0x0a00 : 0x0b00
            event.compound.misc.L.0 = (keyCode << 16) | flags
            let loc = IOGPoint(x: 0, y: 0)
            IOHIDPostEvent(connect, UInt32(NX_SYSDEFINED), loc, &event, UInt32(kNXEventDataVersion), 0, IOOptionBits(0))
        }

        post(down: true)
        post(down: false)
    }

    // MARK: - Helpers

    private func startElapsedTick() {
        elapsedTimer?.invalidate()
        lastElapsedTick = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isMusicPanelVisible else { return }
                self.syncElapsedNow()
            }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    private func syncElapsedNow() {
        let now = Date()
        let dt = now.timeIntervalSince(lastElapsedTick)
        lastElapsedTick = now
        guard dt > 0, !isDraggingSeek, var current = track, current.isPlaying else { return }
        if current.duration > 0 {
            current.elapsed = min(current.elapsed + dt, current.duration)
        } else {
            current.elapsed += dt
        }
        track = current
        updateActiveLyricIndex(for: current.elapsed)
    }

    private func isAppRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func runAppleScript(_ source: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            let script = NSAppleScript(source: source)
            script?.executeAndReturnError(&err)
        }
    }

    private func runAppleScriptOutput(_ source: String) -> String? {
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let res = script.executeAndReturnError(&err)
        if err != nil { return nil }
        return res.stringValue
    }

    private static func appIcon(for bundleID: String) -> NSImage? {
        if let cached = appIconCache[bundleID] {
            return cached
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        appIconCache[bundleID] = icon
        return icon
    }

    private static func displayName(for bundleID: String?) -> String {
        switch bundleID {
        case "com.netease.163music": return "网易云音乐"
        case "com.apple.Music": return "Apple Music"
        case "com.spotify.client": return "Spotify"
        default: return "媒体播放"
        }
    }

    private static func dominantAccent(of image: NSImage) -> Color {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return Color(red: 0.78, green: 0.62, blue: 0.88)
        }
        let size = 8
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Color(red: 0.78, green: 0.62, blue: 0.88)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var weightSum: Double = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let weight = 0.25 + sat * 1.5
            rSum += r * weight
            gSum += g * weight
            bSum += b * weight
            weightSum += weight
        }

        guard weightSum > 0 else {
            return Color(red: 0.78, green: 0.62, blue: 0.88)
        }
        let rAvg = rSum / weightSum
        let gAvg = gSum / weightSum
        let bAvg = bSum / weightSum
        let maxV = max(rAvg, gAvg, bAvg, 0.01)
        let boost = max(1.0, 0.82 / maxV)
        let r = max(min(rAvg * boost, 1.0), 0.32)
        let g = max(min(gAvg * boost, 1.0), 0.32)
        let b = max(min(bAvg * boost, 1.0), 0.32)
        return Color(red: r, green: g, blue: b)
    }
}
