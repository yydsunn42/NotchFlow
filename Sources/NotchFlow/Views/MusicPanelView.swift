import SwiftUI

struct MusicPanelView: View {
    @ObservedObject var mediaService: MediaService

    var body: some View {
        if let track = mediaService.track {
            activePlayer(track)
        } else {
            emptyState
        }
    }

    private func activePlayer(_ track: NowPlayingTrack) -> some View {
        HStack(spacing: 13) {
            artworkView(track)

            if mediaService.showLyricsView {
                lyricsModeContent(track)
            } else {
                playerModeContent(track)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private func playerModeContent(_ track: NowPlayingTrack) -> some View {
        let hasLyric = (mediaService.currentLyricText != nil)

        return VStack(spacing: 3) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(track.title)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(track.artist.isEmpty ? track.sourceName : track.artist)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if mediaService.needsMediaControlHint && !mediaService.isAccessibilityTrusted {
                    Button {
                        mediaService.requestAccessibilityPermission()
                    } label: {
                        Text("授权控制")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.yellow, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("开启「设备控制和数据访问」权限以读取网易云音乐歌曲与歌词")
                } else if mediaService.needsMediaControlHint && track.title == "网易云音乐" {
                    Button {
                        mediaService.copyMediaControlInstallCommand()
                    } label: {
                        Text(mediaService.copiedInstallHint ? "已复制命令" : "解锁封面歌词")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("复制 brew install media-control，安装后无需重启自动解锁封面与歌词")
                } else {
                    AudioVisualizerView(
                        isPlaying: track.isPlaying,
                        accentColor: track.accentColor,
                        barCount: 5,
                        maxHeight: 14,
                        barWidth: 2.2,
                        spacing: 2.0
                    )
                }
            }

            if let lyricLine = mediaService.currentLyricText {
                Text(lyricLine)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(track.accentColor.opacity(0.95))
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 2)
            } else {
                Spacer(minLength: hasLyric ? 2 : 6)
            }

            // Centered 5-button transport bar: Mode | Prev | Play/Pause | Next | Lyrics
            HStack(spacing: 17) {
                Spacer(minLength: 0)

                Button {
                    mediaService.cyclePlaybackMode()
                } label: {
                    Image(systemName: mediaService.playbackMode.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(
                            mediaService.playbackMode.isHighlighted
                                ? track.accentColor
                                : .white.opacity(0.65)
                        )
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(NotchIconPressStyle())
                .help("播放模式：\(mediaService.playbackMode.title)（点击切换）")

                Button {
                    mediaService.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    mediaService.togglePlayPause()
                } label: {
                    Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    mediaService.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        mediaService.toggleLyricsView()
                    }
                } label: {
                    Image(systemName: mediaService.showLyricsView ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(mediaService.showLyricsView ? track.accentColor : .white.opacity(0.72))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(NotchIconPressStyle())
                .help("展开/收起同步歌词")

                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)

            if !hasLyric {
                Spacer(minLength: 4)
            }

            progressBar(track)
        }
    }

    private func lyricsModeContent(_ track: NowPlayingTrack) -> some View {
        VStack(spacing: 4) {
            // Centered mini controls header inside lyrics view
            HStack(spacing: 12) {
                Text(track.title)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    mediaService.cyclePlaybackMode()
                } label: {
                    Image(systemName: mediaService.playbackMode.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            mediaService.playbackMode.isHighlighted ? track.accentColor : .white.opacity(0.65)
                        )
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    mediaService.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    mediaService.togglePlayPause()
                } label: {
                    Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    mediaService.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(NotchIconPressStyle())

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        mediaService.toggleLyricsView()
                    }
                } label: {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(track.accentColor)
                }
                .buttonStyle(NotchIconPressStyle())
                .help("返回播放控制")
            }
            .foregroundStyle(.white.opacity(0.88))

            Spacer(minLength: 2)

            if mediaService.lyrics.isEmpty {
                VStack(spacing: 5) {
                    Text(mediaService.isLoadingMetadata ? "正在匹配同步歌词…" : "暂无同步歌词")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.78))
                    if !mediaService.isAccessibilityTrusted && mediaService.needsMediaControlHint {
                        Button("点此授权读取网易云当前歌曲") {
                            mediaService.requestAccessibilityPermission()
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.yellow, in: Capsule())
                        .buttonStyle(.plain)
                    } else if mediaService.needsMediaControlHint && track.title == "网易云音乐" {
                        Button(mediaService.copiedInstallHint ? "已复制: brew install media-control" : "复制 brew install media-control 解锁") {
                            mediaService.copyMediaControlInstallCommand()
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
            } else {
                let idx = mediaService.activeLyricIndex ?? 0
                let prevLine = idx > 0 ? mediaService.lyrics[idx - 1] : nil
                let currLine = mediaService.lyrics.indices.contains(idx) ? mediaService.lyrics[idx] : nil
                let nextLine = mediaService.lyrics.indices.contains(idx + 1) ? mediaService.lyrics[idx + 1] : nil

                VStack(spacing: 4) {
                    Text(prevLine?.text ?? " ")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.36))
                        .lineLimit(1)

                    VStack(spacing: 1.5) {
                        Text(currLine?.text ?? "")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        if let trans = currLine?.translation, !trans.isEmpty {
                            Text(trans)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(track.accentColor.opacity(0.92))
                                .lineLimit(1)
                        }
                    }

                    Text(nextLine?.text ?? " ")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.42))
                        .lineLimit(1)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .animation(.easeInOut(duration: 0.22), value: idx)
            }

            Spacer(minLength: 2)
            progressBar(track)
        }
    }

    private func artworkView(_ track: NowPlayingTrack) -> some View {
        Button {
            mediaService.openPlayerApp()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let artwork = track.artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 80, height: 80)
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                }

                if let appIcon = track.appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .offset(x: 2, y: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .help("打开 \(track.sourceName)")
    }

    private func progressBar(_ track: NowPlayingTrack) -> some View {
        let duration = max(track.duration, 0)
        let currentProgress: Double = {
            if mediaService.isDraggingSeek { return mediaService.dragFraction }
            guard duration > 0 else { return 0 }
            return min(max(track.elapsed / duration, 0), 1)
        }()
        let displayElapsed = mediaService.isDraggingSeek ? (mediaService.dragFraction * duration) : track.elapsed
        let remaining = max(duration - displayElapsed, 0)

        return VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let knobSize: CGFloat = mediaService.isDraggingSeek ? 11 : 9
                let fillWidth = width * currentProgress
                let knobX = min(max(fillWidth - knobSize / 2, 0), width - knobSize)

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(height: 4.5)

                    Capsule(style: .continuous)
                        .fill(track.accentColor.opacity(0.95))
                        .frame(width: max(4.5, fillWidth), height: 4.5)

                    Circle()
                        .fill(Color.white)
                        .frame(width: knobSize, height: knobSize)
                        .overlay(
                            Circle()
                                .stroke(track.accentColor, lineWidth: 1.5)
                        )
                        .offset(x: knobX)
                }
                .frame(height: 12)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard track.canSeek, duration > 0 else { return }
                            mediaService.isDraggingSeek = true
                            mediaService.dragFraction = min(max(value.location.x / width, 0), 1)
                        }
                        .onEnded { value in
                            guard track.canSeek, duration > 0 else {
                                mediaService.isDraggingSeek = false
                                return
                            }
                            let frac = min(max(value.location.x / width, 0), 1)
                            mediaService.isDraggingSeek = false
                            mediaService.seek(to: frac * duration)
                        }
                )
            }
            .frame(height: 12)

            HStack {
                Text(duration > 0 ? formatTime(displayElapsed) : "--:--")
                Spacer()
                Text(duration > 0 ? "-\(formatTime(remaining))" : track.sourceName)
            }
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.55))
        }
    }

    private var emptyState: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .frame(width: 84, height: 84)
                .overlay {
                    Image(systemName: "music.quarternote.3")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                }

            VStack(alignment: .leading, spacing: 6) {
                Text("网易云音乐未在播放")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))

                Text("仅显示网易云音乐 · 网页视频不打扰刘海")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.52))

                HStack(spacing: 8) {
                    Button {
                        mediaService.launchOrFocusNetEase()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.circle.fill")
                            Text("打开网易云音乐 (⌥⌘M)")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(Color(red: 0.90, green: 0.22, blue: 0.22).opacity(0.85), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func launchMusicButton(title: String, bundleID: String) -> some View {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Button {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            } label: {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct NotchIconPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
