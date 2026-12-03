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
    @Published var interceptSystemHUD = UserDefaults.standard.object(forKey: "interceptSystemHUD") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(interceptSystemHUD, forKey: "interceptSystemHUD")
            if !interceptSystemHUD { activeHUD = nil }
        }
    }

    var isMixerVisible = false {
        didSet {
            guard oldValue != isMixerVisible else { return }
            brightnessTimer?.invalidate()
            brightnessTimer = nil
            if isMixerVisible {
                activeHUD = nil
                refreshBrightness()
                let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.refreshBrightness() }
                }
                timer.tolerance = 0.1
                brightnessTimer = timer
            }
        }
    }

    private var handledKeys = Set<Int32>()
    nonisolated(unsafe) fileprivate var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var tapRetryTimer: Timer?

    private var currentOutputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var volumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var muteListenerBlock: AudioObjectPropertyListenerBlock?
    private var brightnessTimer: Timer?
    private var dismissTask: Task<Void, Never>?

    private var displayServicesHandle: UnsafeMutableRawPointer?
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private var getBrightnessFn: GetBrightnessFn?
    private var setBrightnessFn: SetBrightnessFn?

    init() {
        loadDisplayServices()
        refreshSystemVolume()
        refreshBrightness()
        installAudioListeners()
        installMediaKeyEventTap()
        startTapRetryIfNeeded()
    }

    func stop() {
        dismissTask?.cancel()
        tapRetryTimer?.invalidate()
        tapRetryTimer = nil
        brightnessTimer?.invalidate()
        brightnessTimer = nil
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

    @discardableResult
    func setSystemVolume(_ newValue: Double) -> Bool {
        let device = resolveDefaultOutputDevice()
        guard device != kAudioObjectUnknown else { return false }
        var value = Float32(min(max(newValue, 0), 1))
        let size = UInt32(MemoryLayout.size(ofValue: value))
        func write(_ selector: AudioObjectPropertySelector, element: UInt32) -> Bool {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
        }
        if !write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, element: kAudioObjectPropertyElementMain) {
            let left = write(kAudioDevicePropertyVolumeScalar, element: 1)
            let right = write(kAudioDevicePropertyVolumeScalar, element: 2)
            guard left || right else { return false }
        }
        if value > 0.005 && isSystemMuted { setSystemMuted(false) }
        refreshSystemVolume()
        return true
    }

    @discardableResult
    func toggleSystemMute() -> Bool {
        setSystemMuted(!isSystemMuted)
    }

    @discardableResult
    func setSystemMuted(_ muted: Bool) -> Bool {
        let device = resolveDefaultOutputDevice()
        guard device != kAudioObjectUnknown else { return false }
        var value: UInt32 = muted ? 1 : 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr else { return false }
        refreshSystemVolume()
        return true
    }

    @discardableResult
    func setScreenBrightness(_ newValue: Double) -> Bool {
        guard let setFn = setBrightnessFn, let getFn = getBrightnessFn else { return false }
        let display = CGMainDisplayID()
        var value: Float = 0
        guard getFn(display, &value) == 0,
              setFn(display, Float(min(max(newValue, 0.02), 1))) == 0 else { return false }
        refreshBrightness()
        return true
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

            guard type.rawValue == 14 else {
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

            // The event source is installed on the main run loop. Return the original
            // event to macOS when the current output does not accept the operation.
            let handled = MainActor.assumeIsolated {
                if keyState == 0x0B { return service.handledKeys.remove(keyCode) != nil }
                guard service.interceptSystemHUD, keyState == 0x0A,
                      service.handleHardwareOSDKey(keyCode: keyCode, fineStep: fineStep) else {
                    service.handledKeys.remove(keyCode)
                    return false
                }
                service.handledKeys.insert(keyCode)
                return true
            }
            return handled ? nil : Unmanaged.passUnretained(cgEvent)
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

    private func handleHardwareOSDKey(keyCode: Int32, fineStep: Bool) -> Bool {
        let step = fineStep ? (1.0 / 64.0) : (1.0 / 16.0)
        switch keyCode {
        case 0, 1, 7:
            guard refreshSystemVolume() else { return false }
            switch keyCode {
            case 0:
                let next = isSystemMuted ? max(systemVolume, step) : systemVolume + step
                guard setSystemVolume(next) else { return false }
            case 1:
                let next = max(0, systemVolume - step)
                guard setSystemVolume(next) else { return false }
                if next <= 0.005 { setSystemMuted(true) }
            default:
                guard toggleSystemMute() else { return false }
            }
            presentHUD(kind: .volume, value: systemVolume, isMuted: isSystemMuted)
        case 2, 3:
            refreshBrightness()
            guard setScreenBrightness(screenBrightness + (keyCode == 2 ? step : -step)) else { return false }
            presentHUD(kind: .brightness, value: screenBrightness, isMuted: false)
        default:
            return false
        }
        return true
    }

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
                self?.activeHUD = nil
                // Never pop HUD merely on audio route switches
                self?.refreshSystemVolume()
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
                self.refreshSystemVolume()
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
                self.refreshSystemVolume()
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

    @discardableResult
    private func refreshSystemVolume() -> Bool {
        let deviceID = resolveDefaultOutputDevice()
        guard deviceID != kAudioObjectUnknown else { return false }

        var vol: Float32 = 0
        func readVolume(_ selector: AudioObjectPropertySelector, element: UInt32) -> Bool {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            var size = UInt32(MemoryLayout.size(ofValue: vol))
            return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &vol) == noErr
        }
        let hasVolume = readVolume(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, element: kAudioObjectPropertyElementMain)
            || readVolume(kAudioDevicePropertyVolumeScalar, element: 1)
            || readVolume(kAudioDevicePropertyVolumeScalar, element: 2)

        var muted: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let hasMute = AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muted) == noErr
        if hasVolume { systemVolume = Double(min(max(vol, 0), 1)) }
        isSystemMuted = hasMute && muted != 0
        if activeHUD?.kind == .volume {
            activeHUD = hasVolume ? ActiveHUD(kind: .volume, value: systemVolume, isMuted: isSystemMuted) : nil
        }
        return hasVolume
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


    }

    private func refreshBrightness() {
        var value: Float = 0
        let available = getBrightnessFn?(CGMainDisplayID(), &value) == 0 && setBrightnessFn != nil
        if supportsBrightness != available { supportsBrightness = available }
        if available {
            let measured = Double(min(max(value, 0), 1))
            if measured != screenBrightness { screenBrightness = measured }
        }
    }

    private func presentHUD(kind: HUDKind, value: Double, isMuted: Bool) {
        guard !isMixerVisible else { return }
        activeHUD = ActiveHUD(kind: kind, value: value, isMuted: isMuted)
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.activeHUD = nil
        }
    }
}
