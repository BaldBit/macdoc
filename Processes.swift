// Memory and processor use per app, grouped the way people think about apps:
// all of an app's helper processes count towards the app itself.

import AppKit
import Darwin
import SwiftUI

struct ProcSample {
    let pid: pid_t
    let path: String
    let footprint: UInt64   // the "Memory" column in Activity Monitor
    let cpuNanos: UInt64    // total processor time used so far
    var written: UInt64 = 0 // bytes written to disk so far
    var age = 0.0           // seconds since it started, without sleep

    /// What to count from: the last reading, or nothing for a process that started since. One that is
    /// older but wasn't in the last reading counts from now, or its whole life would land in this moment.
    func since(_ last: ProcSample?, seconds: Double) -> (cpuNanos: UInt64, written: UInt64) {
        if let last, last.path == path, last.cpuNanos <= cpuNanos { return (last.cpuNanos, min(last.written, written)) }
        return age <= seconds + 1 ? (0, 0) : (cpuNanos, written)
    }
}

private let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
}()

/// The process macOS holds responsible for another one, as Activity Monitor shows it. Looked up by
/// name because it isn't in Apple's headers; without it, virtual machines count as macOS.
let responsiblePid: (@convention(c) (pid_t) -> pid_t)? = {
    guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(found, to: (@convention(c) (pid_t) -> pid_t).self)
}()

/// Every process of this user that macOS lets us read (system processes owned
/// by root are not readable and are left out).
func sampleProcesses() -> [pid_t: ProcSample] {
    let capacity = Int(proc_listallpids(nil, 0)) + 128
    var pids = [pid_t](repeating: 0, count: capacity)
    let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
    var samples: [pid_t: ProcSample] = [:]
    var pathBuffer = [CChar](repeating: 0, count: 4096)
    for pid in pids.prefix(max(count, 0)) where pid > 0 {
        var usage = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0, proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 else { continue }
        var path = String(cString: pathBuffer)
        // Docker's memory is nearly all in a virtual machine that macOS runs for it: count it as Docker's.
        if path.hasSuffix("/com.apple.Virtualization.VirtualMachine"), let owner = responsiblePid?(pid), owner > 0, owner != pid,
           proc_pidpath(owner, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
            path = String(cString: pathBuffer)
        }
        let ticks = usage.ri_user_time + usage.ri_system_time, now = mach_absolute_time()
        samples[pid] = ProcSample(pid: pid, path: path, footprint: usage.ri_phys_footprint,
                                  cpuNanos: ticks * UInt64(timebase.numer) / UInt64(timebase.denom),
                                  written: usage.ri_diskio_byteswritten,
                                  age: Double(now - min(usage.ri_proc_start_abstime, now)) * Double(timebase.numer) / Double(timebase.denom) / 1e9)
    }
    return samples
}

struct AppUsage: Identifiable {
    let id: String          // app path, or the program name for command-line tools
    let name: String
    let subtitle: String
    let icon: NSImage
    let isApp: Bool
    let isSystem: Bool
    var pids: [pid_t]
    var memory: UInt64
    var cpu: Double         // percent of the whole processor (all cores)
}

/// What a process belongs to: the outermost .app in its path, macOS itself, or a command-line program.
/// Names and icons barely change, so they are looked up once per program, not every 2 seconds.
nonisolated(unsafe) private var ownerCache: [String: (key: String, name: String, isApp: Bool, isSystem: Bool)] = [:]
nonisolated(unsafe) private var iconCache: [String: NSImage] = [:]
private let cacheLock = NSLock()

func owner(of path: String) -> (key: String, name: String, isApp: Bool, isSystem: Bool) {
    cacheLock.lock(); defer { cacheLock.unlock() }
    if let known = ownerCache[path] { return known }
    let found = findOwner(of: path)
    ownerCache[path] = found
    return found
}

/// The app a running app belongs to: Docker's window is an app of its own inside Docker.app.
func outerApp(_ app: NSRunningApplication) -> String? {
    app.bundleURL.map { owner(of: $0.path + "/").key }
}

private func icon(for o: (key: String, name: String, isApp: Bool, isSystem: Bool)) -> NSImage {
    cacheLock.lock(); defer { cacheLock.unlock() }
    if let known = iconCache[o.key] { return known }
    let image = o.isApp ? NSWorkspace.shared.icon(forFile: o.key)
        : NSImage(systemSymbolName: o.isSystem ? "apple.logo" : "terminal.fill", accessibilityDescription: nil) ?? NSImage()
    iconCache[o.key] = image
    return image
}

private func findOwner(of path: String) -> (key: String, name: String, isApp: Bool, isSystem: Bool) {
    if let range = path.range(of: ".app/") {
        let appPath = String(path[..<range.lowerBound]) + ".app"
        let name = FileManager.default.displayName(atPath: appPath).replacingOccurrences(of: ".app", with: "")
        let system = appPath.hasPrefix("/System/")
        return (appPath, name, true, system)
    }
    if path.hasPrefix("/System/") || path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/") || path.hasPrefix("/Library/Apple/") {
        return ("macOS", "macOS background services", false, true)
    }
    let program = (path as NSString).lastPathComponent
    return ("cli:" + program, program, false, false)
}

/// Full command lines, to say which project a node or python process is running.
private func commandLines() -> [pid_t: String] {
    var lines: [pid_t: String] = [:]
    for line in sh("ps -U \(getuid()) -o pid=,args=").out.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " "), let pid = pid_t(trimmed[..<space]) else { continue }
        lines[pid] = String(trimmed[space...]).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: home, with: "~")
    }
    return lines
}

func groupUsage(previous: [pid_t: ProcSample], current: [pid_t: ProcSample], seconds: Double) -> [AppUsage] {
    let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    let args = commandLines()
    var groups: [String: AppUsage] = [:]
    for (pid, sample) in current {
        let used = sample.cpuNanos - sample.since(previous[pid], seconds: seconds).cpuNanos
        let cpu = seconds > 0 ? Double(used) / (seconds * 1e9) / cores * 100 : 0
        let o = owner(of: sample.path)
        if groups[o.key] == nil {
            let icon = icon(for: o)
            groups[o.key] = AppUsage(id: o.key, name: o.name, subtitle: o.isApp || o.isSystem ? "" : (args[pid] ?? sample.path),
                                     icon: icon, isApp: o.isApp, isSystem: o.isSystem, pids: [], memory: 0, cpu: 0)
        }
        groups[o.key]!.pids.append(pid)
        groups[o.key]!.memory += sample.footprint
        groups[o.key]!.cpu += cpu
    }
    return Array(groups.values)
}

/// From this percentage on, there is no processor left to speak of.
let flatOutCPU = 95.0

/// What keeps the processor busy: the one or two busiest apps, and macOS when it does most of the work.
func busiestApps(_ apps: [AppUsage], busy: Double) -> String {
    let yours = apps.filter { !$0.isSystem }
    let top = yours.filter { $0.cpu >= 2 }.sorted { $0.cpu > $1.cpu }.prefix(2).map(\.name)
    let mostlyMacOS = yours.reduce(0) { $0 + $1.cpu } < busy / 2
    if top.isEmpty { return mostlyMacOS ? "Mostly macOS and short-lived programs." : "Many small programs, none of them very busy." }
    return (mostlyMacOS ? "Mostly macOS and short-lived programs. " : "") + "Busiest app\(top.count == 1 ? "" : "s"): \(top.joined(separator: " and "))."
}

/// The processor share no listed app accounts for: macOS processes that can't be read,
/// and programs that ended between two readings.
func unlistedShare(busy: Double, apps: [AppUsage]) -> Double {
    max(busy - apps.reduce(0) { $0 + $1.cpu }, 0)
}

// MARK: - Whole-Mac numbers

struct MemorySummary {
    var total: UInt64 = ProcessInfo.processInfo.physicalMemory
    var used: UInt64 = 0          // app memory + wired + compressed, as Activity Monitor counts it
    var compressed: UInt64 = 0
    var pressure = 1              // 1 normal, 2 warning, 4 critical
}

func memorySummary() -> MemorySummary {
    var summary = MemorySummary()
    var stats = vm_statistics64()
    var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
    }
    if result == KERN_SUCCESS {
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(stats.internal_page_count) - UInt64(min(stats.purgeable_count, stats.internal_page_count))
        summary.compressed = UInt64(stats.compressor_page_count) * page
        summary.used = (app + UInt64(stats.wire_count)) * page + summary.compressed
    }
    var level: Int32 = 1
    var len = MemoryLayout<Int32>.size
    if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &len, nil, 0) == 0 { summary.pressure = Int(level) }
    return summary
}

/// Processor ticks so far (busy, total), to work out how busy it was between two readings.
func cpuTicks() -> (busy: UInt64, total: UInt64) {
    var load = host_cpu_load_info()
    var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &load) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size) }
    }
    guard result == KERN_SUCCESS else { return (0, 0) }
    let user = UInt64(load.cpu_ticks.0), system = UInt64(load.cpu_ticks.1), idle = UInt64(load.cpu_ticks.2), nice = UInt64(load.cpu_ticks.3)
    return (user + system + nice, user + system + idle + nice)
}

// MARK: - Free up memory

/// Remembers when you last used each app, so "Free up memory" only suggests apps you've left alone.
/// macOS doesn't keep this, so it is watched from the moment MacDoc starts (at login).
@MainActor
final class AppUseTracker {
    static let shared = AppUseTracker()
    let since = Date()
    private(set) var lastUsed: [String: Date] = [:]
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        if let front = NSWorkspace.shared.frontmostApplication.flatMap(outerApp) { lastUsed[front] = Date() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let path = app.flatMap(outerApp) else { return }
                MainActor.assumeIsolated { AppUseTracker.shared.lastUsed[path] = Date() }
            }
        }
    }
}

struct BoostCandidate: Identifiable {
    let app: AppUsage
    let lastUsed: Date?     // nil: not used since MacDoc started
    let idle: Bool          // left alone for a while, so ticked to start with
    var id: String { app.id }
    var isDocker: Bool { app.id == dockerApp }
}

let dockerApp = "/Applications/Docker.app"

/// Apps you could quit to free memory, biggest first. Leaves out macOS, Finder, MacDoc,
/// menu bar helpers (quitting those can switch features off) and the app in front.
@MainActor
func boostCandidates(_ apps: [AppUsage]) -> [BoostCandidate] {
    let tracker = AppUseTracker.shared
    let idleAfter: TimeInterval = 30 * 60
    let running = NSWorkspace.shared.runningApplications
    let front = NSWorkspace.shared.frontmostApplication.flatMap(outerApp)
    return apps.compactMap { app in
        guard app.isApp, !app.isSystem, app.memory >= 200_000_000,
              let process = running.first(where: { $0.activationPolicy == .regular && outerApp($0) == app.id })
                ?? running.first(where: { app.id == dockerApp && $0.bundleURL?.path == app.id }),   // in the menu bar only
              process.bundleIdentifier != "com.apple.finder",
              process.processIdentifier != getpid(),
              app.id != front else { return nil }
        let last = tracker.lastUsed[app.id]
        // Docker works without being in front, so not having used it says nothing.
        let idle = app.id != dockerApp && Date().timeIntervalSince(last ?? tracker.since) >= idleAfter
        return BoostCandidate(app: app, lastUsed: last, idle: idle)
    }
    .sorted { $0.app.memory > $1.app.memory }
}

/// The new readings in the order already on screen, so a row never moves away just as it's clicked.
func inSameOrder(_ new: [BoostCandidate], as old: [BoostCandidate]) -> [BoostCandidate] {
    old.compactMap { o in new.first { $0.id == o.id } } + new.filter { n in !old.contains { $0.id == n.id } }
}

// MARK: - Monitor

@MainActor
final class ProcessMonitor: ObservableObject {
    enum Sort: String, CaseIterable { case memory = "Memory", cpu = "Processor"
        static var options: [(value: Sort, name: String, order: String)] { allCases.map { ($0, $0.rawValue, "highest first") } }
    }

    @Published var apps: [AppUsage] = []
    @Published var memory = MemorySummary()
    @Published var cpuBusy = 0.0
    /// The part of `cpuBusy` that belongs to none of `apps`.
    @Published var unlisted = 0.0
    @Published var sort: Sort = .memory
    @Published var started = false
    /// The last two minutes, one reading every 2 seconds (0...1), for the live graphs.
    @Published var cpuHistory: [Double] = []
    @Published var memoryHistory: [Double] = []
    private var users = 0
    private var previous: [pid_t: ProcSample] = [:]
    private var previousTicks = cpuTicks()
    private var previousTime = Date()
    private var timer: Timer?
    private var sampling = false
    var isRunning: Bool { timer != nil }

    var sorted: [AppUsage] {
        apps.sorted { sort == .memory ? $0.memory > $1.memory : $0.cpu > $1.cpu }
    }

    /// Several screens use the monitor; it runs while at least one of them is showing.
    func start() {
        users += 1
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        users = max(users - 1, 0)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard !sampling else { return }
        sampling = true
        let previous = self.previous
        let oldTime = previousTime
        let oldTicks = previousTicks
        Task.detached {
            // Time, processor and processes are read together, so the shares cover the same moments.
            let now = Date(), ticks = cpuTicks()
            let current = sampleProcesses()
            let groups = groupUsage(previous: previous, current: current, seconds: previous.isEmpty ? 0 : now.timeIntervalSince(oldTime))
            let mem = memorySummary()
            await MainActor.run {
                self.previous = current
                self.previousTime = now
                self.previousTicks = ticks
                // No animation: on macOS every animation frame re-lays out the whole window,
                // and with updates every 2 seconds that cost a fifth of a processor core.
                do {
                    self.apps = groups
                    self.memory = mem
                    let total = Double(ticks.total &- oldTicks.total)
                    if total > 0 { self.cpuBusy = Double(ticks.busy &- oldTicks.busy) / total * 100 }
                    self.unlisted = previous.isEmpty ? 0 : unlistedShare(busy: self.cpuBusy, apps: groups)
                    self.started = true
                }
                if !previous.isEmpty {
                    self.cpuHistory = Array((self.cpuHistory + [self.cpuBusy / 100]).suffix(60))
                    self.memoryHistory = Array((self.memoryHistory + [Double(mem.used) / Double(max(mem.total, 1))]).suffix(60))
                }
                self.sampling = false
            }
        }
    }

    /// Asks an app to quit normally (it can still ask to save documents), or ends a command-line program.
    func quit(_ app: AppUsage) {
        if app.id == dockerApp {
            // Closing its window leaves Docker running, so use its own command, which also stops containers cleanly.
            DispatchQueue.global().async {
                guard sh("docker desktop stop").code != 0 else { return }
                NSWorkspace.shared.runningApplications.filter { outerApp($0) == dockerApp }.forEach { $0.terminate() }
            }
        } else if app.isApp, let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == app.id }) {
            running.terminate()
        } else {
            app.pids.forEach { kill($0, SIGTERM) }
        }
        Task { try? await Task.sleep(for: .seconds(1.5)); refresh() }
    }
}
