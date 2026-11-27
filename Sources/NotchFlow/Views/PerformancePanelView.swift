import SwiftUI

struct PerformancePanelView: View {
    @ObservedObject var systemMonitor: SystemMonitorService

    private let cpuColor = Color(red: 0.25, green: 0.87, blue: 0.56)
    private let memColor = Color(red: 0.98, green: 0.80, blue: 0.14)
    private let batColor = Color(red: 0.56, green: 0.90, blue: 0.25)
    private let netColor = Color(red: 0.26, green: 0.78, blue: 0.95)
    private let diskColor = Color(red: 0.68, green: 0.52, blue: 0.96)

    var body: some View {
        let m = systemMonitor.metrics
        let down = SystemMonitorService.formatRate(m.downloadBytesPerSec)
        let up = SystemMonitorService.formatRate(m.uploadBytesPerSec)
        let thermColor = thermalColor(for: m.thermalLevel)

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                metricCell(
                    icon: "cpu",
                    title: "CPU",
                    color: cpuColor,
                    progress: m.cpuPercent / 100.0,
                    ringCenterText: "\(Int(round(m.cpuPercent)))%",
                    mainValue: "\(Int(round(m.cpuPercent)))%",
                    mainUnit: nil,
                    subtitle: "\(m.cpuCores) 核"
                )
                verticalDivider
                metricCell(
                    icon: "memorychip",
                    title: "内存",
                    color: memColor,
                    progress: m.memoryPercent / 100.0,
                    ringCenterText: "\(Int(round(m.memoryPercent)))%",
                    mainValue: "\(Int(round(m.memoryPercent)))%",
                    mainUnit: nil,
                    subtitle: String(format: "%.1f / %.0f GB", m.memoryUsedGB, m.memoryTotalGB)
                )
                verticalDivider
                metricCell(
                    icon: "battery.100",
                    title: "电池",
                    color: batColor,
                    progress: m.batteryPercent / 100.0,
                    ringCenterText: "\(Int(round(m.batteryPercent)))%",
                    mainValue: "\(Int(round(m.batteryPercent)))%",
                    mainUnit: nil,
                    subtitle: m.batteryStatusText
                )
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            HStack(spacing: 0) {
                metricCell(
                    icon: "arrow.up.arrow.down",
                    title: "网络",
                    color: netColor,
                    progress: m.networkGaugeProgress,
                    ringCenterText: nil,
                    mainValue: down.value,
                    mainUnit: down.unit,
                    subtitle: "↑ \(up.value) \(up.unit)"
                )
                verticalDivider
                metricCell(
                    icon: "internaldrive",
                    title: "磁盘",
                    color: diskColor,
                    progress: m.diskUsedPercent / 100.0,
                    ringCenterText: "\(Int(round(m.diskUsedPercent)))%",
                    mainValue: "\(Int(round(m.diskUsedPercent)))%",
                    mainUnit: nil,
                    subtitle: String(format: "可用 %.0f GB", m.diskAvailableGB)
                )
                verticalDivider
                metricCell(
                    icon: "thermometer.medium",
                    title: "温度",
                    color: thermColor,
                    progress: m.thermalProgress,
                    ringCenterText: nil,
                    mainValue: m.thermalTitle,
                    mainUnit: nil,
                    subtitle: m.thermalSubtitle
                )
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 1, height: 38)
    }

    private func metricCell(
        icon: String,
        title: String,
        color: Color,
        progress: Double,
        ringCenterText: String?,
        mainValue: String,
        mainUnit: String?,
        subtitle: String
    ) -> some View {
        VStack(alignment: .center, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }

            HStack(spacing: 5) {
                SegmentedRingGauge(
                    progress: progress,
                    color: color,
                    systemImage: icon,
                    centerText: ringCenterText,
                    segmentCount: 18,
                    size: 29,
                    tickLength: 4.0,
                    tickWidth: 1.5
                )

                HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                    Text(mainValue)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    if let mainUnit {
                        Text(mainUnit)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
            }

            Text(subtitle)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
    }

    private func thermalColor(for level: Int) -> Color {
        switch level {
        case 0: return Color(red: 0.25, green: 0.87, blue: 0.56)
        case 1: return Color(red: 0.98, green: 0.80, blue: 0.14)
        case 2: return Color.orange
        default: return Color.red
        }
    }
}
