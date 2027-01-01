// Live readings for the Overview tab: processor (per core), memory make-up,
// network and disk speed, battery, temperature state and this Mac's details.

import Darwin
import Foundation
import IOKit
import IOKit.ps
import SwiftUI

struct Sample: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

struct MemoryMakeup {
    var app: UInt64 = 0         // memory apps are using
    var wired: UInt64 = 0       // kept for macOS itself
    var compressed: UInt64 = 0  // squeezed to fit more
    var cached: UInt64 = 0      // files kept for speed; given back when needed
    var free: UInt64 = 0
    var total: UInt64 = ProcessInfo.processInfo.physicalMemory
    var pressure = 1            // 1 normal, 2 warning, 4 critical
    var used: UInt64 { app + wired + compressed }
}

struct BatteryInfo {
    var percent: Int
    var charging: Bool
    var onPower: Bool
    var minutesLeft: Int?       // to empty, or to full while charging
    var health: Int?            // % of the capacity it had when new, from the battery's own figures
    var cycles: Int?
}

// MARK: - Readers

/// Busy share of each core since the previous reading.
final class CoreReader {
    private var previous: [(busy: UInt64, total: UInt64)] = []

    func read() -> [Double] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var now: [(UInt64, UInt64)] = []
        for core in 0..<Int(count) {
            let base = core * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            now.append((user + system + nice, user + system + nice + idle))
        }
        defer { previous = now }
        guard previous.count == now.count else { return Array(repeating: 0, count: now.count) }
        return zip(now, previous).map { n, p in
            let total = Double(n.1 &- p.total)
            return total > 0 ? min(Double(n.0 &- p.busy) / total, 1) : 0
        }
    }
}

func readMemoryMakeup() -> MemoryMakeup {
    var m = MemoryMakeup()
    var stats = vm_statistics64()
    var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let ok = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
    } == KERN_SUCCESS
    if ok {
        let page = UInt64(vm_kernel_page_size)
        let purgeable = UInt64(stats.purgeable_count)
        m.app = (UInt64(stats.internal_page_count) - min(purgeable, UInt64(stats.internal_page_count))) * page
        m.wired = UInt64(stats.wire_count) * page
        m.compressed = UInt64(stats.compressor_page_count) * page
        m.cached = (UInt64(stats.external_page_count) + purgeable) * page
        m.free = m.total > m.used + m.cached ? m.total - m.used - m.cached : 0
    }
    m.pressure = memorySummary().pressure
    return m
}

/// Bytes received and sent so far on all network connections except the Mac talking to itself.
func networkTotals() -> (down: UInt64, up: UInt64) {
    var down: UInt64 = 0, up: UInt64 = 0
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return (0, 0) }
    defer { freeifaddrs(list) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let ifa = cursor {
        defer { cursor = ifa.pointee.ifa_next }
        guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
              let data = ifa.pointee.ifa_data else { continue }
        let name = String(cString: ifa.pointee.ifa_name)
        guard !name.hasPrefix("lo") else { continue }
        let d = data.assumingMemoryBound(to: if_data.self).pointee
        down += UInt64(d.ifi_ibytes)
        up += UInt64(d.ifi_obytes)
    }
    return (down, up)
}

/// Bytes read from and written to disks so far.
func diskTotals() -> (read: UInt64, write: UInt64) {
    var read: UInt64 = 0, write: UInt64 = 0
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return (0, 0) }
    defer { IOObjectRelease(iterator) }
    while case let service = IOIteratorNext(iterator), service != 0 {
        defer { IOObjectRelease(service) }
        guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any] else { continue }
        read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
        write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
    }
    return (read, write)
}

func readBattery() -> BatteryInfo? {
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
        guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
        let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
        let charging = d[kIOPSIsChargingKey] as? Bool ?? false
        let onPower = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let minutes = (charging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int
        var info = BatteryInfo(percent: max > 0 ? current * 100 / max : current, charging: charging, onPower: onPower,
                               minutesLeft: (minutes ?? -1) > 0 ? minutes : nil)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            // Newer Macs keep the capacity figures inside "BatteryData".
            let nested = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            func number(_ key: String) -> Int? {
                (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
                    ?? (nested?[key] as? NSNumber)?.intValue
            }
            info.cycles = number("CycleCount")
            if let design = number("DesignCapacity"), design > 0, let full = number("AppleRawMaxCapacity") ?? number("NominalChargeCapacity") {
                info.health = min(full * 100 / design, 100)
            }
        }
        return info
    }
    return nil
}

/// The health macOS itself shows, which evens out the battery's own day-to-day figures.
/// It comes from a report, so it takes a moment. nil where macOS doesn't give one.
func reportedBatteryHealth() -> Int? { batteryHealth(inReport: sh("system_profiler SPPowerDataType -json").out) }

func batteryHealth(inReport json: String) -> Int? {
    guard let report = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let parts = report["SPPowerDataType"] as? [[String: Any]] else { return nil }
    return parts.lazy.compactMap { $0["sppower_battery_health_info"] as? [String: Any] }.first
        .flatMap { $0["sppower_battery_health_maximum_capacity"] as? String }
        .flatMap { Int($0.filter(\.isNumber)) }
}

func sysctlString(_ name: String) -> String {
    var size = 0
    sysctlbyname(name, nil, &size, nil, 0)
    guard size > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: size)
    sysctlbyname(name, &buffer, &size, nil, 0)
    return String(cString: buffer)
}

// MARK: - Monitor

@MainActor
final class SystemMonitor: ObservableObject {
    static let interval: TimeInterval = 1.5
    static let window: TimeInterval = 120   // seconds of history shown

    @Published var cores: [Double] = []
    @Published var cpu = 0.0
    @Published var cpuHistory: [Sample] = []
    @Published var memory = MemoryMakeup()
    @Published var memoryHistory: [Sample] = []
    @Published var down = 0.0                       // bytes per second
    @Published var up = 0.0
    @Published var downHistory: [Sample] = []
    @Published var upHistory: [Sample] = []
    @Published var read = 0.0                       // bytes per second
    @Published var write = 0.0
    @Published var battery: BatteryInfo?
    @Published var thermal = ProcessInfo.processInfo.thermalState

    var computerName = Host.current().localizedName ?? "This Mac"
    let chip = sysctlString("machdep.cpu.brand_string")
    let model = sysctlString("hw.model")
    let macOS = "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion)"

    private let coreReader = CoreReader()
    private var lastNet = networkTotals()
    private var lastDisk = diskTotals()
    private var lastTime = Date()
    private var timer: Timer?
    private var users = 0

    func start() {
        users += 1
        guard timer == nil else { return }
        // Speeds are measured between two moments, so their first reading waits a little: straight away
        // it would cover almost no time and be wrong. The processor's share then would be MacDoc's own
        // work of opening this page, close to 100%, so its line starts from the reading the menu bar
        // has already, taken before. Each line gets two points at once, as a chart needs two to draw.
        _ = coreReader.read()
        (lastNet, lastDisk, lastTime) = (networkTotals(), diskTotals(), Date())
        let before = SystemStats.shared.cpu / 100
        if cpuHistory.isEmpty, before > 0 {
            cpu = before
            cpuHistory = [Sample(date: Date() - Self.interval, value: before), Sample(date: Date(), value: before)]
        }
        let timer = Timer(fire: Date() + Self.interval, interval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    func stop() {
        users = max(users - 1, 0)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let reader = coreReader
        let (oldNet, oldDisk, oldTime) = (lastNet, lastDisk, lastTime)
        let interval = Self.interval
        Task.detached {
            let cores = reader.read()
            let mem = readMemoryMakeup()
            let net = networkTotals()
            let disk = diskTotals()
            let battery = readBattery()
            let now = Date()
            await MainActor.run {
                let seconds = max(now.timeIntervalSince(oldTime), 0.1)
                let cutoff = now.addingTimeInterval(-Self.window)
                func push(_ list: inout [Sample], _ value: Double) {
                    if list.isEmpty { list.append(Sample(date: now - interval, value: value)) }
                    list.append(Sample(date: now, value: value))
                    list.removeAll { $0.date < cutoff }
                }
                // No animation here: redrawing the charts on every frame of an animation
                // cost about half a core. Numbers and core bars animate on their own.
                do {
                    self.cores = cores
                    self.cpu = cores.isEmpty ? 0 : cores.reduce(0, +) / Double(cores.count)
                    self.memory = mem
                    // Counters can reset when a connection goes away; ignore those jumps.
                    self.down = net.down >= oldNet.down ? Double(net.down - oldNet.down) / seconds : 0
                    self.up = net.up >= oldNet.up ? Double(net.up - oldNet.up) / seconds : 0
                    self.read = disk.read >= oldDisk.read ? Double(disk.read - oldDisk.read) / seconds : 0
                    self.write = disk.write >= oldDisk.write ? Double(disk.write - oldDisk.write) / seconds : 0
                    self.battery = battery
                    self.thermal = ProcessInfo.processInfo.thermalState
                    push(&self.cpuHistory, self.cpu)
                    push(&self.memoryHistory, Double(mem.used) / Double(max(mem.total, 1)))
                    push(&self.downHistory, self.down)
                    push(&self.upHistory, self.up)
                }
                self.lastNet = net
                self.lastDisk = disk
                self.lastTime = now
            }
        }
    }
}

/// "12.4 MB/s", "830 KB/s".
func formatSpeed(_ bytesPerSecond: Double) -> String {
    switch bytesPerSecond {
    case ..<1_000: return "\(Int(bytesPerSecond)) B/s"
    case ..<1_000_000: return String(format: "%.0f KB/s", bytesPerSecond / 1_000)
    case ..<1_000_000_000: return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
    default: return String(format: "%.2f GB/s", bytesPerSecond / 1_000_000_000)
    }
}
