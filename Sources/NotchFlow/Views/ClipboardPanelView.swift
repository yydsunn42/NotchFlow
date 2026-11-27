import SwiftUI

struct ClipboardPanelView: View {
    @ObservedObject var clipboard: ClipboardService

    var body: some View {
        VStack(spacing: 8) {
            headerBar

            let items = clipboard.filteredEntries
            if items.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(items) { entry in
                            clipboardRow(entry)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))

                TextField("筛选剪贴历史…", text: $clipboard.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            Text("\(clipboard.entries.count) 条")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))

            Button {
                clipboard.clearUnpinned()
            } label: {
                Text("清空")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.09), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("清空未固定的剪贴内容")
        }
    }

    private func clipboardRow(_ entry: ClipboardEntry) -> some View {
        let justCopied = clipboard.recentlyCopiedID == entry.id

        return HStack(spacing: 10) {
            leadingBadge(entry)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.previewText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let appName = entry.sourceAppName {
                        Text(appName)
                    }
                    Text(relativeTime(entry.copiedAt))
                }
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.42))
            }

            Spacer(minLength: 6)

            if justCopied {
                Text("已复制")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.25, green: 0.87, blue: 0.56), in: Capsule())
            }

            Button {
                clipboard.togglePin(entry.id)
            } label: {
                Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(entry.isPinned ? Color.orange : .white.opacity(0.4))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)

            Button {
                clipboard.deleteEntry(entry.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(width: 20, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            justCopied ? Color(red: 0.25, green: 0.87, blue: 0.56).opacity(0.14) : Color.white.opacity(0.055),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            clipboard.copyEntry(entry)
        }
    }

    @ViewBuilder
    private func leadingBadge(_ entry: ClipboardEntry) -> some View {
        switch entry.kind {
        case .image:
            if let img = entry.image {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        case .file:
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.blue.opacity(0.2))
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(red: 0.4, green: 0.78, blue: 1.0))
                }
        case .text:
            if let icon = entry.sourceAppIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 24, height: 24)
                    .overlay {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                    }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 22))
                .foregroundStyle(.white.opacity(0.35))
            Text("暂无剪贴记录")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text("复制文本、图片或文件后会自动记录，点击条目即可一键重复制")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.45))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func relativeTime(_ date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 10 { return "刚刚" }
        if diff < 60 { return "\(diff)秒前" }
        if diff < 3600 { return "\(diff / 60)分钟前" }
        return "\(diff / 3600)小时前"
    }
}
