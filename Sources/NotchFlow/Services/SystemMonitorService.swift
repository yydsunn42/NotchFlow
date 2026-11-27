import Darwin
import Foundation
import IOKit.ps
import SwiftUI

struct SystemMetrics {
    var cpuPercent: Double = 0
    var cpuCores: Int = ProcessInfo.processInfo.processorCount

    var memoryPercent: Double = 0
    var memoryUsedGB: Double = 0
    var memoryTotalGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0

    var batteryPercent: Double = 100
    var batteryStatusText: String = "电源供电"
    var hasBattery: Bool = false

    var downloadBytesPerSec: Double = 0
    var uploadBytesPerSec: Double = 0
    var networkGaugeProgress: Double = 0

    var diskUsedPercent: Double = 0
    var diskAvailableGB: Double = 0

    var thermalTitle: String = "正常"
    var thermalSubtitle: String = "全速"
    var thermalProgress: Double = 0.25
    var thermalLevel: Int = 0
}

/// Samples CPU, memory, battery, network throughput, disk usage, and thermal state
/// only while the performance panel is visible.
@MainActor
final class SystemMonitorService: ObservableObject {
    @Published private(set) var metrics = SystemMetrics()

    private var timer: Timer?
    private var prevCPUTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    private var prevNetBytes: (rx: UInt64, tx: UInt64, timestamp: Date)?

    func startPolling() {
        guard timer == nil else { return }
        sampleAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.timer != nil else { return }
            self.sampleAll()
        }
        let t = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleAll()
            }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        prevCPUTicks = nil
        prevNetBytes = nil
    }

    func sampleAll() {
        var next = metrics
        sampleCPU(into: &next)
        sampleMemory(into: &next)
        sampleBattery(into: &next)
        sampleNetwork(into: &next)
        sampleDisk(into: &next)
        sampleThermal(into: &next)
        metrics = next
    }

    private func sampleCPU(into out: inout SystemMetrics) {
        out.cpuCores = ProcessInfo.processInfo.processorCount
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        var cpuInfo = host_cpu_load_info_data_t()
        let result = withUnsafeMutablePointer(to: &cpuInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let user = UInt64(cpuInfo.cpu_ticks.0)
        let system = UInt64(cpuInfo.cpu_ticks.1)
        let idle = UInt64(cpuInfo.cpu_ticks.2)
        let nice = UInt64(cpuInfo.cpu_ticks.3)

        if let prev = prevCPUTicks {
            let dUser = user &- prev.user
            let dSys = system &- prev.system
            let dIdle = idle &- prev.idle
            let dNice = nice &- prev.nice
            let total = dUser + dSys + dIdle + dNice
            if total > 0 {
                let busy = Double(dUser + dSys + dNice)
                out.cpuPercent = min(max((busy / Double(total)) * 100.0, 0), 100)
            }
        }
        prevCPUTicks = (user, system, idle, nice)
    }

    private func sampleMemory(into out: inout SystemMetrics) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        out.memoryTotalGB = totalBytes / 1_073_741_824.0

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = Double(pageSize)
        let usedPages = Double(vmStats.active_count)
            + Double(vmStats.wire_count)
            + Double(vmStats.compressor_page_count)
        let usedBytes = usedPages * page
        out.memoryUsedGB = usedBytes / 1_073_741_824.0
        if totalBytes > 0 {
            out.memoryPercent = min(max((usedBytes / totalBytes) * 100.0, 0), 100)
        }
    }

    private func sampleBattery(into out: inout SystemMetrics) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            out.hasBattery = false
            out.batteryPercent = 100
            out.batteryStatusText = "电源供电"
            return
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let type = desc[kIOPSTypeKey as String] as? String,
               type == (kIOPSInternalBatteryType as String)
            {
                let current = (desc[kIOPSCurrentCapacityKey as String] as? Double) ?? 0
                let maxCap = (desc[kIOPSMaxCapacityKey as String] as? Double) ?? 100
                let pct = maxCap > 0 ? (current / maxCap) * 100.0 : current
                let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
                let isCharged = (desc[kIOPSIsChargedKey as String] as? Bool) ?? false
                let powerSource = desc[kIOPSPowerSourceStateKey as String] as? String

                out.hasBattery = true
                out.batteryPercent = min(max(pct, 0), 100)
                if isCharging {
                    out.batteryStatusText = "正在充电"
                } else if isCharged {
                    out.batteryStatusText = "已充满"
                } else if powerSource == (kIOPSACPowerValue as String) {
                    out.batteryStatusText = "已接电源"
                } else {
                    out.batteryStatusText = "未在充电"
                }
                return
            }
        }

        out.hasBattery = false
        out.batteryPercent = 100
        out.batteryStatusText = "电源供电"
    }

    private func sampleNetwork(into out: inout SystemMetrics) {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else { return }
        defer { freeifaddrs(ifaddrPtr) }

        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let addr = cursor {
            defer { cursor = addr.pointee.ifa_next }
            guard let sa = addr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK) else { continue }
            let name = String(cString: addr.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let flags = Int32(addr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0 else { continue }

            if let data = addr.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                totalRx &+= UInt64(data.pointee.ifi_ibytes)
                totalTx &+= UInt64(data.pointee.ifi_obytes)
            }
        }

        let now = Date()
        if let prev = prevNetBytes {
            let dt = now.timeIntervalSince(prev.timestamp)
            if dt > 0.1 {
                let dRx = totalRx >= prev.rx ? Double(totalRx - prev.rx) : 0
                let dTx = totalTx >= prev.tx ? Double(totalTx - prev.tx) : 0
                out.downloadBytesPerSec = dRx / dt
                out.uploadBytesPerSec = dTx / dt
                // Log scale 1 KB/s .. 20 MB/s into 0.05..1.0 for clean ring visual
                let combinedKB = max((out.downloadBytesPerSec + out.uploadBytesPerSec) / 1024.0, 0)
                if combinedKB < 1 {
                    out.networkGaugeProgress = 0.04
                } else {
                    let norm = log10(combinedKB) / log10(20_480.0)
                    out.networkGaugeProgress = min(max(norm, 0.08), 1.0)
                }
            }
        }
        prevNetBytes = (totalRx, totalTx, now)
    }

    private func sampleDisk(into out: inout SystemMetrics) {
        let rootURL = URL(fileURLWithPath: "/")
        guard let values = try? rootURL.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]) else { return }

        if let total = values.volumeTotalCapacity,
           let avail = values.volumeAvailableCapacityForImportantUsage,
           total > 0
        {
            let totalD = Double(total)
            let availD = Double(avail)
            let used = max(totalD - availD, 0)
            out.diskUsedPercent = min(max((used / totalD) * 100.0, 0), 100)
            out.diskAvailableGB = availD / 1_000_000_000.0
        }
    }

    private func sampleThermal(into out: inout SystemMetrics) {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            out.thermalTitle = "正常"
            out.thermalSubtitle = "全速"
            out.thermalProgress = 0.29
            out.thermalLevel = 0
        case .fair:
            out.thermalTitle = "温热"
            out.thermalSubtitle = "轻载"
            out.thermalProgress = 0.54
            out.thermalLevel = 1
        case .serious:
            out.thermalTitle = "偏热"
            out.thermalSubtitle = "降频"
            out.thermalProgress = 0.79
            out.thermalLevel = 2
        case .critical:
            out.thermalTitle = "过热"
            out.thermalSubtitle = "限频"
            out.thermalProgress = 1.0
            out.thermalLevel = 3
        @unknown default:
            out.thermalTitle = "正常"
            out.thermalSubtitle = "全速"
            out.thermalProgress = 0.29
            out.thermalLevel = 0
        }
    }

    static func formatRate(_ bytesPerSec: Double) -> (value: String, unit: String) {
        if bytesPerSec >= 1_048_576 {
            return (String(format: "%.1f", bytesPerSec / 1_048_576.0), "MB/s")
        } else if bytesPerSec >= 1024 {
            return (String(format: "%.1f", bytesPerSec / 1024.0), "KB/s")
        } else {
            return (String(format: "%.0f", max(bytesPerSec, 0)), "B/s")
        }
    }
}
