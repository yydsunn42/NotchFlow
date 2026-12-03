import AppKit
import Foundation

enum ClipboardKind {
    case text
    case image
    case file
}

struct ClipboardEntry: Identifiable {
    let id: UUID
    let kind: ClipboardKind
    let previewText: String
    let fullText: String?
    let image: NSImage?
    let fileURLs: [URL]
    let sourceAppName: String?
    let sourceAppIcon: NSImage?
    let copiedAt: Date
    var isPinned: Bool
    let fingerprint: String
}

/// Polls the system pasteboard and keeps a lightweight in-memory history of text, images, and files.
@MainActor
final class ClipboardService: ObservableObject {
    @Published private(set) var entries: [ClipboardEntry] = []
    @Published var searchQuery: String = ""
    @Published private(set) var recentlyCopiedID: UUID?

    @Published var isPaused = UserDefaults.standard.bool(forKey: "clipboardPaused") {
        didSet {
            UserDefaults.standard.set(isPaused, forKey: "clipboardPaused")
            lastChangeCount = NSPasteboard.general.changeCount
            if isPaused { stop() } else { start() }
        }
    }

    private var lastChangeCount: Int
    private var pollTimer: Timer?
    private let maxUnpinnedCount = 24
    private var iconCache: [String: NSImage] = [:]

    init() {
        lastChangeCount = NSPasteboard.general.changeCount
        guard !isPaused else { return }
        captureInitialIfPresent()
        start()
    }

    func start() {
        guard pollTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkPasteboard()
            }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    var filteredEntries: [ClipboardEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { entry in
            entry.previewText.lowercased().contains(q)
                || (entry.sourceAppName?.lowercased().contains(q) ?? false)
        }
    }

    func copyEntry(_ entry: ClipboardEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch entry.kind {
        case .text:
            if let text = entry.fullText {
                pb.setString(text, forType: .string)
            }
        case .image:
            if let image = entry.image {
                pb.writeObjects([image])
            }
        case .file:
            if !entry.fileURLs.isEmpty {
                pb.writeObjects(entry.fileURLs as [NSURL])
            }
        }

        lastChangeCount = pb.changeCount
        recentlyCopiedID = entry.id

        // Move unpinned item to top of its group for convenience
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            var item = entries.remove(at: idx)
            item = ClipboardEntry(
                id: item.id,
                kind: item.kind,
                previewText: item.previewText,
                fullText: item.fullText,
                image: item.image,
                fileURLs: item.fileURLs,
                sourceAppName: item.sourceAppName,
                sourceAppIcon: item.sourceAppIcon,
                copiedAt: Date(),
                isPinned: item.isPinned,
                fingerprint: item.fingerprint
            )
            insertSorted(item)
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if self?.recentlyCopiedID == entry.id {
                self?.recentlyCopiedID = nil
            }
        }
    }

    func togglePin(_ id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        var item = entries.remove(at: idx)
        item.isPinned.toggle()
        insertSorted(item)
    }

    func deleteEntry(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    func clearUnpinned() {
        entries.removeAll { !$0.isPinned }
    }

    private func captureInitialIfPresent() {
        if let entry = readCurrentPasteboard(includeSourceApp: false) {
            insertSorted(entry)
        }
    }

    private func checkPasteboard() {
        let currentCount = NSPasteboard.general.changeCount
        guard !isPaused, currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount
        guard let entry = readCurrentPasteboard(includeSourceApp: true) else { return }
        insertSorted(entry)
    }

    private func cachedAppIcon(for app: NSRunningApplication?) -> NSImage? {
        guard let app else { return nil }
        let key = app.bundleIdentifier ?? app.localizedName ?? ""
        if !key.isEmpty, let cached = iconCache[key] {
            return cached
        }
        guard let rawIcon = app.icon else { return nil }
        let small = downsample(image: rawIcon, maxDimension: 32)
        if !key.isEmpty {
            if iconCache.count >= 32 {
                iconCache.removeAll()
            }
            iconCache[key] = small
        }
        return small
    }

    private func readCurrentPasteboard(includeSourceApp: Bool) -> ClipboardEntry? {
        let pb = NSPasteboard.general
        let excludedTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
        guard !excludedTypes.contains(where: { pb.types?.contains(NSPasteboard.PasteboardType($0)) == true }) else { return nil }
        let frontApp = includeSourceApp ? NSWorkspace.shared.frontmostApplication : nil
        let appName = frontApp?.localizedName
        let appIcon = cachedAppIcon(for: frontApp)

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL], !urls.isEmpty {
            let names = urls.map { $0.lastPathComponent }.joined(separator: ", ")
            let fp = "file|\(urls.map(\.path).joined(separator: "|"))"
            return ClipboardEntry(
                id: UUID(),
                kind: .file,
                previewText: names,
                fullText: urls.map(\.path).joined(separator: "\n"),
                image: nil,
                fileURLs: urls,
                sourceAppName: appName,
                sourceAppIcon: appIcon,
                copiedAt: Date(),
                isPinned: false,
                fingerprint: fp
            )
        }

        if let rawText = pb.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let clippedFull = String(rawText.prefix(40_000))
            let singleLine = trimmed
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
            let preview = String(singleLine.prefix(240))
            let fp = "text|\(clippedFull.hashValue)"
            return ClipboardEntry(
                id: UUID(),
                kind: .text,
                previewText: preview,
                fullText: clippedFull,
                image: nil,
                fileURLs: [],
                sourceAppName: appName,
                sourceAppIcon: appIcon,
                copiedAt: Date(),
                isPinned: false,
                fingerprint: fp
            )
        }

        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let img = images.first
        {
            let thumb = downsample(image: img, maxDimension: 240)
            let dims = "\(Int(img.size.width))×\(Int(img.size.height))"
            let fp = "img|\(dims)|\(thumb.tiffRepresentation?.prefix(256).hashValue ?? 0)"
            return ClipboardEntry(
                id: UUID(),
                kind: .image,
                previewText: "图片 (\(dims))",
                fullText: nil,
                image: thumb,
                fileURLs: [],
                sourceAppName: appName,
                sourceAppIcon: appIcon,
                copiedAt: Date(),
                isPinned: false,
                fingerprint: fp
            )
        }

        return nil
    }

    private func insertSorted(_ newEntry: ClipboardEntry) {
        var wasPinned = newEntry.isPinned
        if let existingIdx = entries.firstIndex(where: { $0.fingerprint == newEntry.fingerprint }) {
            wasPinned = entries[existingIdx].isPinned || newEntry.isPinned
            entries.remove(at: existingIdx)
        }

        let item = ClipboardEntry(
            id: newEntry.id,
            kind: newEntry.kind,
            previewText: newEntry.previewText,
            fullText: newEntry.fullText,
            image: newEntry.image,
            fileURLs: newEntry.fileURLs,
            sourceAppName: newEntry.sourceAppName,
            sourceAppIcon: newEntry.sourceAppIcon,
            copiedAt: newEntry.copiedAt,
            isPinned: wasPinned,
            fingerprint: newEntry.fingerprint
        )

        entries.insert(item, at: 0)
        // Keep pinned items first, ordered by recency
        let pinned = entries.filter(\.isPinned).sorted { $0.copiedAt > $1.copiedAt }
        let unpinned = entries.filter { !$0.isPinned }.sorted { $0.copiedAt > $1.copiedAt }
        entries = pinned + Array(unpinned.prefix(maxUnpinnedCount))
    }

    private func downsample(image: NSImage, maxDimension: CGFloat) -> NSImage {
        let size = image.size
        guard size.width > 0 && size.height > 0 else { return image }
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        if scale >= 1.0 { return image }
        let target = NSSize(width: round(size.width * scale), height: round(size.height * scale))
        let out = NSImage(size: target)
        out.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1.0)
        out.unlockFocus()
        return out
    }
}
