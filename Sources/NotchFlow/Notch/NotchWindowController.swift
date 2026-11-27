import AppKit
import Combine
import SwiftUI

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Manages the borderless top-edge notch overlay panel, dynamic mouse passthrough,
/// hover-open/close debouncing, and multi-screen anchoring.
@MainActor
final class NotchWindowController: NSObject {
    private let appState: AppState
    private var panel: NotchPanel!
    private var hostingView: NSHostingView<NotchRootView>!
    private var geometry: NotchGeometry

    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private var localMouseDownMonitor: Any?
    private var localScrollMonitor: Any?

    private var accumulatedSwipeX: CGFloat = 0
    private var lastSwipeTriggeredAt: Date = .distantPast

    private var hoverOpenTask: Task<Void, Never>?
    private var hoverCloseTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    private var stateCancellables = Set<AnyCancellable>()

    init(appState: AppState) {
        self.appState = appState
        let screen = NotchGeometry.resolveScreen(at: appState.selectedScreenIndex) ?? NSScreen.main ?? NSScreen.screens[0]
        self.geometry = NotchGeometry.forScreen(screen)
        super.init()

        setupPanel(on: screen)
        setupMonitors()
        observeState()
    }

    deinit {
        if let m = globalMouseMoveMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMoveMonitor { NSEvent.removeMonitor(m) }
        if let m = globalMouseDownMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseDownMonitor { NSEvent.removeMonitor(m) }
        if let m = localScrollMonitor { NSEvent.removeMonitor(m) }
        if let obs = screenObserver { NotificationCenter.default.removeObserver(obs) }
        hoverOpenTask?.cancel()
        hoverCloseTask?.cancel()
    }

    private func setupPanel(on screen: NSScreen) {
        geometry = NotchGeometry.forScreen(screen)
        let frame = geometry.panelFrame

        let panel = NotchPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true

        let rootView = NotchRootView(appState: appState, geometry: geometry)
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting

        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    private func observeState() {
        appState.$selectedScreenIndex
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.reanchorToCurrentScreen()
                }
            }
            .store(in: &stateCancellables)

        appState.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateMousePassthrough()
                }
            }
            .store(in: &stateCancellables)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reanchorToCurrentScreen()
            }
        }
    }

    private func reanchorToCurrentScreen() {
        guard let screen = NotchGeometry.resolveScreen(at: appState.selectedScreenIndex) else { return }
        geometry = NotchGeometry.forScreen(screen)
        let frame = geometry.panelFrame
        panel.setFrame(frame, display: true)
        hostingView.rootView = NotchRootView(appState: appState, geometry: geometry)
        updateMousePassthrough()
    }

    private func setupMonitors() {
        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handleMouseMoved() }
            } else {
                Task { @MainActor in
                    self?.handleMouseMoved()
                }
            }
        }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handleMouseMoved() }
            } else {
                Task { @MainActor in
                    self?.handleMouseMoved()
                }
            }
            return event
        }
        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.handleGlobalClickOutside()
            }
        }
        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handleLocalClick()
            }
            return event
        }
        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            self?.handleScrollEvent(event)
            return event
        }
    }

    private func handleScrollEvent(_ event: NSEvent) {
        guard appState.isExpanded else {
            accumulatedSwipeX = 0
            return
        }
        if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .began {
            accumulatedSwipeX = 0
            return
        }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        guard abs(dx) > abs(dy) * 1.4 && abs(dx) > 0.5 else { return }

        let now = Date()
        guard now.timeIntervalSince(lastSwipeTriggeredAt) >= 0.38 else {
            accumulatedSwipeX = 0
            return
        }

        accumulatedSwipeX += dx
        if abs(accumulatedSwipeX) >= 40 {
            let delta = accumulatedSwipeX < 0 ? 1 : -1
            accumulatedSwipeX = 0
            lastSwipeTriggeredAt = now
            Task { @MainActor [weak self] in
                withAnimation(.easeInOut(duration: 0.16)) {
                    self?.appState.stepTab(by: delta)
                }
            }
        }
    }

    private func currentHitRect() -> CGRect {
        let rect = geometry.activeScreenRect(
            isExpanded: appState.isExpanded,
            hasDropDownAlert: appState.activeAlert != nil,
            leftWingWidth: appState.compactLeftWingWidth,
            rightWingWidth: appState.compactRightWingWidth
        )
        if appState.isExpanded {
            return rect.insetBy(dx: -4, dy: -4)
        } else {
            return CGRect(
                x: rect.minX - 6,
                y: rect.minY - 6,
                width: rect.width + 12,
                height: rect.height + 6
            )
        }
    }

    private func isPointInActiveAlertBar(_ point: CGPoint) -> Bool {
        guard !appState.isExpanded, appState.activeAlert != nil else { return false }
        let rect = geometry.alertBarScreenRect(
            leftWingWidth: appState.compactLeftWingWidth,
            rightWingWidth: appState.compactRightWingWidth
        )
        return rect.insetBy(dx: -4, dy: -4).contains(point)
    }

    private func updateMousePassthrough() {
        let inside = currentHitRect().contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
    }

    private func handleMouseMoved() {
        let point = NSEvent.mouseLocation
        let hitRect = currentHitRect()
        let inside = hitRect.contains(point)

        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }

        if appState.isHoveringNotch != inside {
            appState.isHoveringNotch = inside
        }

        if inside {
            hoverCloseTask?.cancel()
            hoverCloseTask = nil
            if isPointInActiveAlertBar(point) {
                hoverOpenTask?.cancel()
                hoverOpenTask = nil
                return
            }
            if !appState.isExpanded && hoverOpenTask == nil {
                hoverOpenTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 130_000_000)
                    guard !Task.isCancelled, let self else { return }
                    let nowPt = NSEvent.mouseLocation
                    if self.currentHitRect().contains(nowPt) && !self.isPointInActiveAlertBar(nowPt) {
                        self.appState.isExpanded = true
                    }
                    self.hoverOpenTask = nil
                }
            }
        } else {
            hoverOpenTask?.cancel()
            hoverOpenTask = nil
            if appState.isExpanded && !appState.isPinned && hoverCloseTask == nil {
                hoverCloseTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 360_000_000)
                    guard !Task.isCancelled, let self else { return }
                    if !self.currentHitRect().contains(NSEvent.mouseLocation) && !self.appState.isPinned {
                        self.appState.isExpanded = false
                    }
                    self.hoverCloseTask = nil
                }
            }
        }
    }

    private func handleGlobalClickOutside() {
        guard appState.isExpanded && !appState.isPinned else { return }
        if !currentHitRect().contains(NSEvent.mouseLocation) {
            hoverOpenTask?.cancel()
            hoverCloseTask?.cancel()
            appState.isExpanded = false
        }
    }

    private func handleLocalClick() {
        let point = NSEvent.mouseLocation
        if isPointInActiveAlertBar(point) {
            hoverOpenTask?.cancel()
            hoverOpenTask = nil
            return
        }
        if !appState.isExpanded && currentHitRect().contains(point) {
            hoverOpenTask?.cancel()
            appState.isExpanded = true
        } else if appState.isExpanded && appState.activeTab == .clipboard {
            panel.makeKey()
        }
    }
}
