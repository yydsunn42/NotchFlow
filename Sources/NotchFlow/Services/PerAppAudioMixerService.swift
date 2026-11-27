import AppKit
import AudioToolbox
import CoreAudio
import Foundation

struct AudioAppItem: Identifiable {
    let id: pid_t
    let processObjectID: AudioObjectID
    let name: String
    let bundleIdentifier: String?
    let icon: NSImage?
    let isPlayingAudio: Bool
    var volume: Float // 0.0 ... 1.5
    var isMuted: Bool
    var isTapActive: Bool
}

private enum MixerError: LocalizedError {
    case tapCreationFailed(OSStatus)
    case tapUIDUnavailable
    case aggregateCreationFailed(OSStatus)
    case ioProcFailed(OSStatus)
    case deviceStartFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .tapCreationFailed(let st):
            if st == kAudioHardwareIllegalOperationError || st == -66748 {
                return "需要授予「系统音频录制」权限才能独立调节应用音量"
            }
            return "创建音频分流失败 (错误码 \(st))，请检查系统音频录制权限"
        case .tapUIDUnavailable:
            return "无法获取音频分流标识"
        case .aggregateCreationFailed(let st):
            return "创建音频混音设备失败 (错误码 \(st))"
        case .ioProcFailed(let st):
            return "注册音频处理回调失败 (错误码 \(st))"
        case .deviceStartFailed(let st):
            return "启动独立音量控制失败 (错误码 \(st))"
        }
    }
}

/// Real-time Core Audio Process Tap session for a single process.
/// Audio IO callback performs zero heap allocations and zero locks.
private final class AppTapSession {
    let pid: pid_t
    var processObjectID: AudioObjectID
    private(set) var targetGain: Float

    private let gainPtr: UnsafeMutablePointer<Float>
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    init(pid: pid_t, processObjectID: AudioObjectID, initialGain: Float) {
        self.pid = pid
        self.processObjectID = processObjectID
        self.targetGain = initialGain
        self.gainPtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        self.gainPtr.initialize(to: initialGain)
    }

    deinit {
        stop()
        gainPtr.deinitialize(count: 1)
        gainPtr.deallocate()
    }

    func setGain(_ gain: Float) {
        targetGain = gain
        gainPtr.pointee = gain
    }

    func start(outputDeviceUID: String) throws {
        guard #available(macOS 14.2, *) else {
            throw MixerError.tapCreationFailed(kAudioHardwareUnsupportedOperationError)
        }
        stop()

        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        desc.name = "NotchFlow Tap \(pid)"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            throw MixerError.tapCreationFailed(tapStatus)
        }
        tapID = newTapID

        guard let tapUID = Self.readTapUID(tapID: newTapID) else {
            stop()
            throw MixerError.tapUIDUnavailable
        }

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchFlow Mixer \(pid)",
            kAudioAggregateDeviceUIDKey: "com.notchflow.agg.\(pid).\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceClockDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ],
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false
        ]

        var newAggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDescription as CFDictionary, &newAggID)
        guard aggStatus == noErr, newAggID != kAudioObjectUnknown else {
            stop()
            throw MixerError.aggregateCreationFailed(aggStatus)
        }
        aggregateDeviceID = newAggID

        let gainPointer = self.gainPtr
        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggID, nil) {
            _, inInputData, _, outOutputData, _ in
            let gain = gainPointer.pointee
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            let outList = UnsafeMutableAudioBufferListPointer(outOutputData)
            let pairCount = min(inList.count, outList.count)

            for i in 0..<pairCount {
                let outBuf = outList[i]
                guard let outRaw = outBuf.mData, outBuf.mDataByteSize > 0 else { continue }
                let inBuf = inList[i]
                guard let inRaw = inBuf.mData, inBuf.mDataByteSize > 0 else {
                    memset(outRaw, 0, Int(outBuf.mDataByteSize))
                    continue
                }

                let copyBytes = Int(min(inBuf.mDataByteSize, outBuf.mDataByteSize))
                if gain <= 0.0001 {
                    memset(outRaw, 0, Int(outBuf.mDataByteSize))
                    continue
                }

                let sampleCount = copyBytes / MemoryLayout<Float>.size
                let src = inRaw.assumingMemoryBound(to: Float.self)
                let dst = outRaw.assumingMemoryBound(to: Float.self)

                if abs(gain - 1.0) < 0.001 {
                    memcpy(outRaw, inRaw, copyBytes)
                } else if gain <= 1.0 {
                    for s in 0..<sampleCount {
                        dst[s] = src[s] * gain
                    }
                } else {
                    for s in 0..<sampleCount {
                        let scaled = src[s] * gain
                        dst[s] = max(-1.0, min(1.0, scaled))
                    }
                }

                if Int(outBuf.mDataByteSize) > copyBytes {
                    memset(outRaw.advanced(by: copyBytes), 0, Int(outBuf.mDataByteSize) - copyBytes)
                }
            }

            if outList.count > pairCount {
                for i in pairCount..<outList.count {
                    let outBuf = outList[i]
                    if let outRaw = outBuf.mData, outBuf.mDataByteSize > 0 {
                        memset(outRaw, 0, Int(outBuf.mDataByteSize))
                    }
                }
            }
        }

        guard procStatus == noErr, let createdProcID = newProcID else {
            stop()
            throw MixerError.ioProcFailed(procStatus)
        }
        ioProcID = createdProcID

        let startStatus = AudioDeviceStart(newAggID, createdProcID)
        guard startStatus == noErr else {
            stop()
            throw MixerError.deviceStartFailed(startStatus)
        }
    }

    func stop() {
        if aggregateDeviceID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateDeviceID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
                self.ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = kAudioObjectUnknown
        }
    }

    private static func readTapUID(tapID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr else { return nil }
        return cfStr?.takeRetainedValue() as String?
    }
}

/// Discovers active audio-producing applications and provides independent per-app
/// volume and mute control via macOS Core Audio Process Taps.
@MainActor
final class PerAppAudioMixerService: ObservableObject {
    @Published private(set) var apps: [AudioAppItem] = []
    @Published private(set) var permissionError: String?

    private struct DesiredSetting {
        var volume: Float
        var isMuted: Bool
    }

    private var desiredSettings: [pid_t: DesiredSetting] = [:]
    private var activeSessions: [pid_t: AppTapSession] = [:]
    private var pollTimer: Timer?
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var isPanelVisible = false

    init() {
        installDefaultOutputListener()
    }

    func setPanelVisible(_ visible: Bool) {
        isPanelVisible = visible
        if visible {
            refreshApps()
            startPolling()
        } else {
            stopPolling()
        }
    }

    func refreshApps() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let processIDs = Self.fetchAudioProcessObjects()

        var discovered: [AudioAppItem] = []
        var seenPIDs = Set<pid_t>()

        for objID in processIDs {
            guard let pid = Self.readPID(for: objID), pid > 0, pid != ownPID else { continue }
            guard !seenPIDs.contains(pid) else { continue }

            let isPlaying = Self.readIsRunningOutput(for: objID)
            let hasActiveTap = activeSessions[pid] != nil
            guard isPlaying || hasActiveTap else { continue }

            seenPIDs.insert(pid)
            let runningApp = NSRunningApplication(processIdentifier: pid)
            let bundleID = Self.readBundleID(for: objID) ?? runningApp?.bundleIdentifier
            let name = runningApp?.localizedName ?? Self.fallbackName(bundleID: bundleID, pid: pid)
            let icon = runningApp?.icon ?? Self.icon(for: bundleID)

            let setting = desiredSettings[pid] ?? DesiredSetting(volume: 1.0, isMuted: false)

            discovered.append(
                AudioAppItem(
                    id: pid,
                    processObjectID: objID,
                    name: name,
                    bundleIdentifier: bundleID,
                    icon: icon,
                    isPlayingAudio: isPlaying,
                    volume: setting.volume,
                    isMuted: setting.isMuted,
                    isTapActive: hasActiveTap
                )
            )
        }

        discovered.sort {
            if $0.isPlayingAudio != $1.isPlayingAudio {
                return $0.isPlayingAudio && !$1.isPlayingAudio
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        // Clean up sessions for processes that exited
        let activePIDs = Set(discovered.map(\.id))
        for (pid, session) in activeSessions where !activePIDs.contains(pid) {
            session.stop()
            activeSessions.removeValue(forKey: pid)
        }

        apps = discovered
    }

    func setVolume(for pid: pid_t, volume: Float) {
        // Gentle magnetic snap around 100%
        let snapped: Float = abs(volume - 1.0) < 0.025 ? 1.0 : min(max(volume, 0.0), 1.5)
        var setting = desiredSettings[pid] ?? DesiredSetting(volume: 1.0, isMuted: false)
        setting.volume = snapped
        if snapped > 0.01 && setting.isMuted {
            setting.isMuted = false
        }
        desiredSettings[pid] = setting
        applySetting(for: pid, setting: setting)
    }

    func toggleMute(for pid: pid_t) {
        var setting = desiredSettings[pid] ?? DesiredSetting(volume: 1.0, isMuted: false)
        setting.isMuted.toggle()
        desiredSettings[pid] = setting
        applySetting(for: pid, setting: setting)
    }

    func resetVolume(for pid: pid_t) {
        let setting = DesiredSetting(volume: 1.0, isMuted: false)
        desiredSettings[pid] = setting
        applySetting(for: pid, setting: setting)
    }

    func openAudioPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func teardownAllTaps() {
        stopPolling()
        removeDefaultOutputListener()
        for session in activeSessions.values {
            session.stop()
        }
        activeSessions.removeAll()
        desiredSettings.removeAll()
        apps = apps.map {
            var copy = $0
            copy.volume = 1.0
            copy.isMuted = false
            copy.isTapActive = false
            return copy
        }
    }

    // MARK: - Tap Lifecycle

    private func applySetting(for pid: pid_t, setting: DesiredSetting) {
        let needsTap = setting.isMuted || abs(setting.volume - 1.0) >= 0.02
        let gain: Float = setting.isMuted ? 0.0 : setting.volume

        if !needsTap {
            if let existing = activeSessions.removeValue(forKey: pid) {
                existing.stop()
            }
            permissionError = nil
            updateAppRow(pid: pid, setting: setting, tapActive: false)
            return
        }

        if let existing = activeSessions[pid] {
            existing.setGain(gain)
            permissionError = nil
            updateAppRow(pid: pid, setting: setting, tapActive: true)
            return
        }

        guard let item = apps.first(where: { $0.id == pid }),
              let outputUID = Self.defaultOutputDeviceUID()
        else {
            updateAppRow(pid: pid, setting: setting, tapActive: false)
            return
        }

        let session = AppTapSession(pid: pid, processObjectID: item.processObjectID, initialGain: gain)
        do {
            try session.start(outputDeviceUID: outputUID)
            activeSessions[pid] = session
            permissionError = nil
            updateAppRow(pid: pid, setting: setting, tapActive: true)
        } catch {
            session.stop()
            permissionError = error.localizedDescription
            desiredSettings[pid] = DesiredSetting(volume: 1.0, isMuted: false)
            updateAppRow(pid: pid, setting: DesiredSetting(volume: 1.0, isMuted: false), tapActive: false)
        }
    }

    private func updateAppRow(pid: pid_t, setting: DesiredSetting, tapActive: Bool) {
        guard let idx = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[idx].volume = setting.volume
        apps[idx].isMuted = setting.isMuted
        apps[idx].isTapActive = tapActive
    }

    private func rebuildActiveTapsForDeviceChange() {
        guard !activeSessions.isEmpty, let newUID = Self.defaultOutputDeviceUID() else { return }
        let snapshot = activeSessions
        for (pid, session) in snapshot {
            do {
                try session.start(outputDeviceUID: newUID)
            } catch {
                session.stop()
                activeSessions.removeValue(forKey: pid)
                desiredSettings[pid] = DesiredSetting(volume: 1.0, isMuted: false)
                permissionError = error.localizedDescription
            }
        }
        if isPanelVisible {
            refreshApps()
        }
    }

    // MARK: - Polling & Output Device Monitoring

    private func startPolling() {
        guard pollTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshApps()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func installDefaultOutputListener() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.rebuildActiveTapsForDeviceChange()
            }
        }
        defaultOutputListener = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            DispatchQueue.main,
            block
        )
    }

    private func removeDefaultOutputListener() {
        guard let block = defaultOutputListener else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            DispatchQueue.main,
            block
        )
        defaultOutputListener = nil
    }

    // MARK: - CoreAudio Query Helpers

    nonisolated static func isBundleOutputtingAudio(_ targetBundleID: String) -> Bool {
        let prefix = targetBundleID + "."
        let processObjects = fetchAudioProcessObjects()
        for objID in processObjects {
            guard readIsRunningOutput(for: objID) else { continue }
            if let bid = readBundleID(for: objID), (bid == targetBundleID || bid.hasPrefix(prefix)) {
                return true
            }
            if let pid = readPID(for: objID),
               let app = NSRunningApplication(processIdentifier: pid),
               app.bundleIdentifier == targetBundleID
            {
                return true
            }
        }
        return false
    }

    private nonisolated static func fetchAudioProcessObjects() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0
        else { return [] }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var list = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &list) == noErr else {
            return []
        }
        return list
    }

    private nonisolated static func readPID(for processObjectID: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(processObjectID, &addr, 0, nil, &size, &pid) == noErr else {
            return nil
        }
        return pid
    }

    private nonisolated static func readIsRunningOutput(for processObjectID: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(processObjectID, &addr, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    private nonisolated static func readBundleID(for processObjectID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(processObjectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr else { return nil }
        return cfStr?.takeRetainedValue() as String?
    }

    private static func defaultOutputDeviceUID() -> String? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devAddr, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown
        else { return nil }

        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, ptr)
        }
        guard status == noErr else { return nil }
        return cfStr?.takeRetainedValue() as String?
    }

    private static func fallbackName(bundleID: String?, pid: pid_t) -> String {
        if let bundleID, let last = bundleID.split(separator: ".").last {
            return String(last)
        }
        return "进程 \(pid)"
    }

    private static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
