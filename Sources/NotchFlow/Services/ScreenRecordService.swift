import AppKit

/// Launches the built-in macOS screen recording / screenshot toolbar on demand.
@MainActor
final class ScreenRecordService: ObservableObject {
    @Published private(set) var lastTriggeredAt: Date?

    func launchSystemRecorder() {
        lastTriggeredAt = Date()
        let screenshotURL = URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
        if FileManager.default.fileExists(atPath: screenshotURL.path) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: screenshotURL, configuration: config) { [weak self] _, error in
                if error != nil {
                    Task { @MainActor in
                        self?.launchFallbackScreencapture()
                    }
                }
            }
        } else {
            launchFallbackScreencapture()
        }
    }

    private func launchFallbackScreencapture() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-U"]
        try? process.run()
    }
}
