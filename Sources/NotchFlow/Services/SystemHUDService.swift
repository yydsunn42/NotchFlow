import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Foundation

enum HUDKind {
    case volume
    case brightness
}

struct ActiveHUD {
    let kind: HUDKind
    let value: Double
    let isMuted: Bool
}

/// Observes and controls system output volume and built-in display brightness.
/// Uses a CGEventTap on hardware Volume/Mute/Brightness keys to smoothly replace
/// the native macOS HUD overlay without phantom ambient-brightness popups.
@MainActor
final class SystemHUDService: ObservableObject {
    @Published private(set) var activeHUD: ActiveHUD?
    @Published private(set) var systemVolume: Double = 0.5
    @Published private(set) var isSystemMuted: Bool = false
    @Published private(set) var screenBrightness: Double = 0.7
    @Published private(set) var supportsBrightness: Bool = false
    @Published private(set) var isEventTapActive: Bool = false
    @Published var interceptSystemHUD: Bool = true {
        didSet {
            interceptFlag = interceptSystemHUD
        }
    }

    var suppressHUD: Bool = false

    nonisolated(unsafe) fileprivate var interceptFlag: Bool = true
    nonisolated(unsafe) fileprivate var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var tapRetryTimer: Timer?

    private var currentOutputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var volumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var muteListenerBlock: AudioObjectPropertyListenerBlock?
    private var brightnessFallbackTimer: Timer?
    private var lastSampledBrightness: Double = 0.7
    private var dismissTask: Task<Void, Never>?

    private var displayServicesHandle: UnsafeMutableRawPointer?
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private var getBrightnessFn: GetBrightnessFn?
    private var setBrightnessFn: SetBrightnessFn?

    init() {
        loadDisplayServices()
        refreshSystemVolume(showHUD: false)
        refreshBrightness()
        installAudioListeners()
        installMediaKeyEventTap()
        startTapRetryIfNeeded()
        startBrightnessFallbackWatcherIfNeeded()
    }

    func stop() {
        dismissTask?.cancel()
        tapRetryTimer?.invalidate()
        tapRetryTimer = nil
        brightnessFallbackTimer?.invalidate()
        brightnessFallbackTimer = nil
        removeMediaKeyEventTap()
        removeDeviceAudioListeners()
        if let block = defaultDeviceListenerBlock {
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
            defaultDeviceListenerBlock = nil
        }
        if let h = displayServicesHandle {
            dlclose(h)
            displayServicesHandle = nil
        }
    }

    // MARK: - Public Controls

    func setSystemVolume(_ newValue: Double) {
        let clamped = min(max(newValue, 0), 1)
        let deviceID = resolveDefaultOutputDevice()
        guard deviceID != kAudioObjectUnknown else { return }

        var vol = Float32(clamped)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectHasProperty(deviceID, &addr) {
            AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &vol)
        } else {
            for ch: UInt32 in [1, 2] {
                var chAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: ch
                )
                if AudioObjectHasProperty(deviceID, &chAddr) {
                    AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, size, &vol)
                }
            }
        }
        systemVolume = clamped
        if clamped > 0.005 && isSystemMuted {
            setSystemMuted(false)
        }
    }

    func toggleSystemMute() {
        setSystemMuted(!isSystemMuted)
    }

    func setSystemMuted(_ muted: Bool) {
        let deviceID = resolveDefaultOutputDevice()
        guard deviceID != kAudioObjectUnknown else { return }
        var muteVal: UInt32 = muted ? 1 : 0
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &addr) {
            AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muteVal)
        }
        isSystemMuted = muted
    }

    func setScreenBrightness(_ newValue: Double) {
        guard let setFn = setBrightnessFn else { return }
        let clamped = Float(min(max(newValue, 0.02), 1.0))
        let res = setFn(CGMainDisplayID(), clamped)
        if res == 0 {
            screenBrightness = Double(clamped)
        }
    }

    func openAccessibilitySettings() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - CGEventTap for Replacing Native Volume/Brightness OSD

    private func installMediaKeyEventTap() {
        guard eventTap == nil, AXIsProcessTrusted() else { return }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        let tapCallback: CGEventTapCallBack = { _, type, cgEvent, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(cgEvent) }
            let service = Unmanaged<SystemHUDService>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = service.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(cgEvent)
            }

            guard service.interceptFlag, type.rawValue == 14 else {
                return Unmanaged.passUnretained(cgEvent)
            }

            guard let nsEvent = NSEvent(cgEvent: cgEvent),
                  nsEvent.subtype.rawValue == 8
            else {
                return Unmanaged.passUnretained(cgEvent)
            }

            let data1 = nsEvent.data1
            let keyCode = Int32((data1 & 0xFFFF_0000) >> 16)
            let keyFlags = Int32(data1 & 0x0000_FFFF)
            let keyState = (keyFlags & 0xFF00) >> 8
            let fineStep = nsEvent.modifierFlags.contains([.shift, .option])

            // Only intercept hardware Volume Up(0), Volume Down(1), Brightness Up(2), Brightness Down(3), Mute(7)
            guard [0, 1, 2, 3, 7].contains(keyCode) else {
                return Unmanaged.passUnretained(cgEvent)
            }

            if keyState == 0x0A {
                DispatchQueue.main.async {
                    service.handleHardwareOSDKey(keyCode: keyCode, fineStep: fineStep)
                }
            }
            // Suppress stock macOS HUD by swallowing both key-down (0x0A) and key-up (0x0B)
            return nil
        }

        let createdTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: userInfo
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: userInfo
        )

        guard let tap = createdTap else {
            isEventTapActive = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventTapSource = source
        isEventTapActive = true
        brightnessFallbackTimer?.invalidate()
        brightnessFallbackTimer = nil
    }

    private func removeMediaKeyEventTap() {
        if let source = eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            eventTapSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isEventTapActive = false
    }

    private func startTapRetryIfNeeded() {
        guard eventTap == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if self.eventTap != nil {
                    timer.invalidate()
                    self.tapRetryTimer = nil
                    return
                }
                if AXIsProcessTrusted() {
                    self.installMediaKeyEventTap()
                    if self.eventTap != nil {
                        timer.invalidate()
                        self.tapRetryTimer = nil
                    }
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        tapRetryTimer = t
    }

    private func handleHardwareOSDKey(keyCode: Int32, fineStep: Bool) {
        let step = fineStep ? (1.0 / 64.0) : (1.0 / 16.0)

        switch keyCode {
        case 0: // Volume Up
            refreshSystemVolume(showHUD: false)
            let next = isSystemMuted ? max(systemVolume, step) : min(1.0, systemVolume + step)
            setSystemVolume(next)
            presentHUD(kind: .volume, value: next, isMuted: false)
        case 1: // Volume Down
            refreshSystemVolume(showHUD: false)
            let next = max(0.0, systemVolume - step)
            setSystemVolume(next)
            if next <= 0.005 {
                setSystemMuted(true)
                presentHUD(kind: .volume, value: 0.0, isMuted: true)
            } else {
                presentHUD(kind: .volume, value: next, isMuted: false)
            }
        case 7: // Mute toggle
            refreshSystemVolume(showHUD: false)
            toggleSystemMute()
            presentHUD(kind: .volume, value: isSystemMuted ? 0.0 : systemVolume, isMuted: isSystemMuted)
        case 2: // Brightness Up
            refreshBrightness()
            let next = min(1.0, screenBrightness + step)
            setScreenBrightness(next)
            presentHUD(kind: .brightness, value: next, isMuted: false)
        case 3: // Brightness Down
            refreshBrightness()
            let next = max(0.02, screenBrightness - step)
            setScreenBrightness(next)
            presentHUD(kind: .brightness, value: next, isMuted: false)
        default:
            break
        }
    }

    // MARK: - CoreAudio Volume Listeners (Only fallback if EventTap inactive)

    private func resolveDefaultOutputDevice() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
    }

    private func installAudioListeners() {
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.reattachDeviceAudioListeners()
                // Never pop HUD merely on audio route switches
                self?.refreshSystemVolume(showHUD: false)
            }
        }
        defaultDeviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            DispatchQueue.main,
            block
        )
        reattachDeviceAudioListeners()
    }

    private func reattachDeviceAudioListeners() {
        removeDeviceAudioListeners()
        let deviceID = resolveDefaultOutputDevice()
        guard deviceID != kAudioObjectUnknown else { return }
        currentOutputDeviceID = deviceID

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if !AudioObjectHasProperty(deviceID, &volAddr) {
            volAddr.mSelector = kAudioDevicePropertyVolumeScalar
            volAddr.mElement = 1
        }
        let vBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                // When CGEventTap is active, keyboard presses already display the HUD;
                // ignore background CoreAudio micro-adjustments to prevent phantom popups.
                let fallbackShow = (self.eventTap == nil)
                self.refreshSystemVolume(showHUD: fallbackShow)
            }
        }
        volumeListenerBlock = vBlock
        if AudioObjectHasProperty(deviceID, &volAddr) {
            AudioObjectAddPropertyListenerBlock(deviceID, &volAddr, DispatchQueue.main, vBlock)
        }

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let mBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                let fallbackShow = (self.eventTap == nil)
                self.refreshSystemVolume(showHUD: fallbackShow)
            }
        }
        muteListenerBlock = mBlock
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            AudioObjectAddPropertyListenerBlock(deviceID, &muteAddr, DispatchQueue.main, mBlock)
        }
    }

    private func removeDeviceAudioListeners() {
        guard currentOutputDeviceID != kAudioObjectUnknown else { return }
        if let vBlock = volumeListenerBlock {
            var volAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(currentOutputDeviceID, &volAddr, DispatchQueue.main, vBlock)
            volAddr.mSelector = kAudioDevicePropertyVolumeScalar
            volAddr.mElement = 1
            AudioObjectRemovePropertyListenerBlock(currentOutputDeviceID, &volAddr, DispatchQueue.main, vBlock)
            volumeListenerBlock = nil
        }
        if let mBlock = muteListenerBlock {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(currentOutputDeviceID, &muteAddr, DispatchQueue.main, mBlock)
            muteListenerBlock = nil
        }
        currentOutputDeviceID = AudioObjectID(kAudioObjectUnknown)
    }

    private func refreshSystemVolume(showHUD: Bool) {
        let deviceID = resolveDefaultOutputDevice()
        guard deviceID != kAudioObjectUnknown else { return }

        var vol: Float32 = Float32(systemVolume)
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &volSize, &vol)
        } else {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 1
            )
            if AudioObjectHasProperty(deviceID, &chAddr) {
                AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &volSize, &vol)
            }
        }

        var muted: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muted)
        }

        let newVol = Double(min(max(vol, 0), 1))
        let newMute = (muted != 0)
        // Require significant change (>= 4%) in fallback mode to eliminate micro-jitter popups
        let changed = abs(newVol - systemVolume) >= 0.04 || newMute != isSystemMuted

        systemVolume = newVol
        isSystemMuted = newMute

        if showHUD && changed {
            presentHUD(kind: .volume, value: newVol, isMuted: newMute)
        }
    }

    // MARK: - Display Brightness

    private func loadDisplayServices() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        displayServicesHandle = handle

        if let getSym = dlsym(handle, "DisplayServicesGetBrightness") {
            getBrightnessFn = unsafeBitCast(getSym, to: GetBrightnessFn.self)
        }
        if let setSym = dlsym(handle, "DisplayServicesSetBrightness") {
            setBrightnessFn = unsafeBitCast(setSym, to: SetBrightnessFn.self)
        }

        var testVal: Float = 0
        if let getFn = getBrightnessFn, getFn(CGMainDisplayID(), &testVal) == 0 {
            supportsBrightness = true
            let clamped = Double(min(max(testVal, 0), 1))
            screenBrightness = clamped
            lastSampledBrightness = clamped
        }
    }

    private func startBrightnessFallbackWatcherIfNeeded() {
        guard supportsBrightness, eventTap == nil, brightnessFallbackTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollBrightnessFallback()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        brightnessFallbackTimer = t
    }

    private func pollBrightnessFallback() {
        guard eventTap == nil, let getFn = getBrightnessFn else { return }
        var val: Float = 0
        guard getFn(CGMainDisplayID(), &val) == 0 else { return }
        let newVal = Double(min(max(val, 0), 1))
        let delta = abs(newVal - lastSampledBrightness)
        lastSampledBrightness = newVal
        screenBrightness = newVal
        // Ignore < 3.2% ambient-light / True Tone drift; catch ~6.25% manual F1/F2 key steps
        if delta >= 0.032 {
            presentHUD(kind: .brightness, value: newVal, isMuted: false)
        }
    }

    private func refreshBrightness() {
        guard let getFn = getBrightnessFn else { return }
        var val: Float = 0
        guard getFn(CGMainDisplayID(), &val) == 0 else { return }
        let clamped = Double(min(max(val, 0), 1))
        screenBrightness = clamped
        lastSampledBrightness = clamped
    }

    private func presentHUD(kind: HUDKind, value: Double, isMuted: Bool) {
        guard !suppressHUD else { return }
        activeHUD = ActiveHUD(kind: kind, value: value, isMuted: isMuted)
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.activeHUD = nil
        }
    }
}
