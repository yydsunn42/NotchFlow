import SwiftUI

struct AudioMixerPanelView: View {
    @ObservedObject var systemHUD: SystemHUDService
    @ObservedObject var audioMixer: PerAppAudioMixerService

    var body: some View {
        VStack(spacing: 6) {
            masterControlsBar

            if systemHUD.interceptSystemHUD && !systemHUD.isEventTapActive {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text("未接管硬件按键，系统原生音量/亮度弹窗会同时出现")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    Spacer()
                    Button("去授权隐藏") {
                        systemHUD.openAccessibilitySettings()
                    }
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange, in: Capsule())
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            if let error = audioMixer.permissionError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                    Spacer()
                    Button("打开权限设置") {
                        audioMixer.openAudioPermissionSettings()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.yellow, in: Capsule())
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if audioMixer.apps.isEmpty {
                emptyAppsState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(audioMixer.apps) { item in
                            appMixerRow(item)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var masterControlsBar: some View {
        HStack(spacing: 12) {
            // System Volume
            HStack(spacing: 7) {
                Button {
                    systemHUD.toggleSystemMute()
                } label: {
                    Image(systemName: systemHUD.isSystemMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(systemHUD.isSystemMuted ? .red : .white.opacity(0.88))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                NotchSliderView(
                    value: systemHUD.isSystemMuted ? 0 : systemHUD.systemVolume,
                    range: 0...1,
                    accentColor: Color(red: 0.35, green: 0.78, blue: 1.0)
                ) { newVal in
                    systemHUD.setSystemVolume(newVal)
                }

                Text("\(Int(round((systemHUD.isSystemMuted ? 0 : systemHUD.systemVolume) * 100)))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 34, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            // Screen Brightness
            if systemHUD.supportsBrightness {
                HStack(spacing: 7) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.25))
                        .frame(width: 22, height: 22)

                    NotchSliderView(
                        value: systemHUD.screenBrightness,
                        range: 0.02...1.0,
                        accentColor: Color(red: 1.0, green: 0.78, blue: 0.25)
                    ) { newVal in
                        systemHUD.setScreenBrightness(newVal)
                    }

                    Text("\(Int(round(systemHUD.screenBrightness * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 34, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func appMixerRow(_ item: AudioAppItem) -> some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                if let icon = item.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 24, height: 24)
                        .overlay {
                            Image(systemName: "app.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                }

                if item.isPlayingAudio {
                    Circle()
                        .fill(Color(red: 0.25, green: 0.87, blue: 0.56))
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.2))
                        .offset(x: 2, y: 2)
                }
            }

            Text(item.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .frame(width: 86, alignment: .leading)

            Button {
                audioMixer.toggleMute(for: item.id)
            } label: {
                Image(systemName: item.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.isMuted ? .red : .white.opacity(0.68))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)

            NotchSliderView(
                value: Double(item.isMuted ? 0 : item.volume),
                range: 0...1.5,
                accentColor: item.isTapActive ? Color(red: 0.25, green: 0.87, blue: 0.56) : Color(red: 0.35, green: 0.78, blue: 1.0),
                referenceMark: 1.0
            ) { newVal in
                audioMixer.setVolume(for: item.id, volume: Float(newVal))
            }

            Button {
                audioMixer.resetVolume(for: item.id)
            } label: {
                Text(item.isMuted ? "静音" : "\(Int(round(item.volume * 100)))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(item.isTapActive ? Color(red: 0.25, green: 0.87, blue: 0.56) : .white.opacity(0.6))
                    .frame(width: 40, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .help("点击重置为 100%")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private var emptyAppsState: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 4)
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
            Text("当前没有正在播放声音的软件")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text("当网易云音乐、浏览器、微信等发出声音时，会自动出现在这里供你单独调节音量")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity)
    }
}
