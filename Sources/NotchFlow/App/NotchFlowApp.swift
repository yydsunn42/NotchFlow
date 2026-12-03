import AppKit
import SwiftUI

@main
struct NotchFlowMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var appState: AppState!
    private var windowController: NotchWindowController!
    private var statusItem: NSStatusItem!

    private weak var expandMenuItem: NSMenuItem?
    private weak var pinMenuItem: NSMenuItem?
    private weak var keepAwakeMenuItem: NSMenuItem?
    private weak var hudInterceptMenuItem: NSMenuItem?
    private weak var clipboardPauseMenuItem: NSMenuItem?
    private weak var onlineMetadataMenuItem: NSMenuItem?
    private weak var neteaseOnlyMenuItem: NSMenuItem?
    private weak var launchAtLoginMenuItem: NSMenuItem?

    private var globalShortcutMonitor: Any?
    private var localShortcutMonitor: Any?

    private let launchAgentLabel = "com.notchflow.app"

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState = AppState()
        windowController = NotchWindowController(appState: appState)
        setupStatusItem()
        setupGlobalShortcuts()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let m = globalShortcutMonitor { NSEvent.removeMonitor(m) }
        if let m = localShortcutMonitor { NSEvent.removeMonitor(m) }
        appState.shutdownAll()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(
                systemSymbolName: "rectangle.topthird.inset.filled",
                accessibilityDescription: "NotchFlow"
            )
            image?.isTemplate = true
            button.image = image
            button.toolTip = "NotchFlow"
        }

        let menu = NSMenu()

        let expandItem = NSMenuItem(title: "展开/收起刘海", action: #selector(handleToggleExpand), keyEquivalent: "")
        expandItem.target = self
        menu.addItem(expandItem)
        self.expandMenuItem = expandItem

        let pinItem = NSMenuItem(title: "固定展开", action: #selector(handleTogglePin), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)
        self.pinMenuItem = pinItem

        let screenItem = NSMenuItem(title: "切换屏幕", action: #selector(handleCycleScreen), keyEquivalent: "")
        screenItem.target = self
        menu.addItem(screenItem)

        menu.addItem(.separator())

        let awakeItem = NSMenuItem(title: "保持唤醒", action: #selector(handleToggleKeepAwake), keyEquivalent: "")
        awakeItem.target = self
        menu.addItem(awakeItem)
        self.keepAwakeMenuItem = awakeItem

        let hudItem = NSMenuItem(title: "接管系统音量/亮度 HUD", action: #selector(handleToggleHUDIntercept), keyEquivalent: "")
        hudItem.target = self
        menu.addItem(hudItem)
        self.hudInterceptMenuItem = hudItem

        let clipboardPause = NSMenuItem(title: "暂停剪贴板记录", action: #selector(toggleClipboardPause), keyEquivalent: "")
        clipboardPause.target = self
        menu.addItem(clipboardPause)
        clipboardPauseMenuItem = clipboardPause

        let onlineMetadata = NSMenuItem(title: "联网获取歌词与封面", action: #selector(toggleOnlineMetadata), keyEquivalent: "")
        onlineMetadata.target = self
        menu.addItem(onlineMetadata)
        onlineMetadataMenuItem = onlineMetadata

        let neteaseItem = NSMenuItem(title: "仅显示网易云音乐", action: #selector(handleToggleNeteaseOnly), keyEquivalent: "")
        neteaseItem.target = self
        menu.addItem(neteaseItem)
        self.neteaseOnlyMenuItem = neteaseItem

        let openNeteaseItem = NSMenuItem(title: "打开网易云音乐 (⌥⌘M)", action: #selector(handleOpenNetease), keyEquivalent: "")
        openNeteaseItem.target = self
        menu.addItem(openNeteaseItem)

        let recordItem = NSMenuItem(title: "系统屏幕录制", action: #selector(handleScreenRecord), keyEquivalent: "")
        recordItem.target = self
        menu.addItem(recordItem)

        let integrationsItem = NSMenuItem(title: "打开 Agent 接入配置", action: #selector(handleOpenIntegrations), keyEquivalent: "")
        integrationsItem.target = self
        menu.addItem(integrationsItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "开机自启动", action: #selector(handleToggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        self.launchAtLoginMenuItem = loginItem

        let quitItem = NSMenuItem(title: "退出 NotchFlow", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.delegate = self
        statusItem.menu = menu
        refreshMenuTitles()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshMenuTitles()
    }

    private func refreshMenuTitles() {
        expandMenuItem?.title = appState.isExpanded ? "收起刘海" : "展开刘海"
        pinMenuItem?.state = appState.isPinned ? .on : .off
        keepAwakeMenuItem?.state = appState.keepAwake.isActive ? .on : .off
        hudInterceptMenuItem?.state = appState.systemHUD.interceptSystemHUD ? .on : .off
        clipboardPauseMenuItem?.state = appState.clipboard.isPaused ? .on : .off
        onlineMetadataMenuItem?.state = appState.mediaService.onlineMetadataEnabled ? .on : .off
        neteaseOnlyMenuItem?.state = appState.mediaService.neteaseOnlyMode ? .on : .off
        launchAtLoginMenuItem?.state = FileManager.default.fileExists(atPath: launchAgentURL.path) ? .on : .off
    }

    private func setupGlobalShortcuts() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // Option + Command + M (keyCode 46)
            if event.keyCode == 46 && flags == [.option, .command] {
                Task { @MainActor in
                    self?.appState.mediaService.launchOrFocusNetEase()
                }
            }
        }
        globalShortcutMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
            return event
        }
    }

    @objc private func toggleClipboardPause() {
        appState.clipboard.isPaused.toggle()
    }

    @objc private func toggleOnlineMetadata() {
        appState.mediaService.onlineMetadataEnabled.toggle()
    }

    @objc private func handleToggleHUDIntercept() {
        appState.systemHUD.interceptSystemHUD.toggle()
    }

    @objc private func handleToggleNeteaseOnly() {
        appState.mediaService.neteaseOnlyMode.toggle()
    }

    @objc private func handleOpenNetease() {
        appState.mediaService.launchOrFocusNetEase()
    }

    @objc private func handleToggleExpand() {
        appState.toggleExpanded()
    }

    @objc private func handleTogglePin() {
        appState.togglePinned()
    }

    @objc private func handleCycleScreen() {
        appState.cycleScreen()
    }

    @objc private func handleToggleKeepAwake() {
        appState.keepAwake.toggle()
    }

    @objc private func handleScreenRecord() {
        appState.triggerScreenRecord()
    }

    @objc private func handleOpenIntegrations() {
        appState.agentMonitor.openIntegrationsFolder()
    }

    @objc private func handleToggleLaunchAtLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentURL.path) {
            try? fm.removeItem(at: launchAgentURL)
        } else {
            let execPath = Bundle.main.executablePath ?? "/Applications/NotchFlow.app/Contents/MacOS/NotchFlow"
            let dir = launchAgentURL.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: launchAgentURL)
            }
        }
        refreshMenuTitles()
    }

    @objc private func handleQuit() {
        NSApplication.shared.terminate(nil)
    }
}
