// MacDoc's black box: one reading a minute of what the Mac and its busiest apps were doing,
// kept for a week on this Mac only, and the plain rules that turn readings into "what happened".

import AppKit
import Darwin
import Foundation

/// One app's part in a reading. Short names keep the saved files small.
struct AppShare: Codable, Equatable {
    let k: String       // the app's path, "cli:name" or "macOS"
    var c: Double       // processor, percent of the whole processor
    var m: Int64        // memory in bytes
    var w: Int64        // written to disk since the last reading
    var name: String {
        if k == "macOS" { return "macOS background services" }
        if k.hasPrefix("cli:") { return String(k.dropFirst(4)) }
        return ((k as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}

struct Reading: Codable, Equatable {
    var date: Date
    var cpu: Double          // percent
    var memory: Double       // 0...1
    var pressure: Int        // 1 normal, 2 warning, 4 critical
    var swap: Int64
    var free: Int64          // disk space
    var battery: Int?        // percent
    var onPower = true
    /// Seconds the Mac slept just before this reading.
    var slept: Double?
    var apps: [AppShare]
}

// MARK: - What happened

struct HistoryEvent: Identifiable, Equatable {
    enum Kind: String { case processor, memory, space, battery, sleepBattery }
    let kind: Kind
    let start: Date
    let end: Date
    let title: String
    let detail: String
    /// The app most likely behind it.
    let culprit: String?
    var id: String { "\(kind.rawValue)-\(start.timeIntervalSince1970)" }
}

enum EventRules {
    static let busyCPU = 85.0                     // percent, whole processor
    static let slowMinutes = 3.0                  // at least this long to count as a slowdown
    static let spaceDrop: Int64 = 5 * gb          // within `spaceWindow`
    static let spaceWindow: TimeInterval = 3600
    static let drainPercent = 10                  // battery percent within `drainWindow`
    static let drainWindow: TimeInterval = 1800
    static let sleepDrainPercent = 8              // battery percent lost in one sleep...
    static let sleepDrainPerHour = 1.5            // ...at this rate or faster
    static let longGap: TimeInterval = 150        // readings further apart than this aren't one stretch
}

func findEvents(_ readings: [Reading]) -> [HistoryEvent] {
    (slowdowns(readings) + spaceLosses(readings) + drains(readings)).sorted { $0.start > $1.start }
}

/// Whether the battery was kept full on the cable nearly all the time, on at least five days.
/// That ages a battery faster than use does.
func staysFull(_ readings: [Reading]) -> Bool {
    let known = readings.filter { $0.battery != nil }
    let days = Set(known.map { Calendar.current.startOfDay(for: $0.date) })
    // Ten hours of readings at least, so a few short looks don't decide it.
    guard days.count >= 5, known.count >= 600 else { return false }
    return known.filter { $0.onPower && $0.battery! >= 95 }.count * 10 >= known.count * 9
}

/// Totals per app over some readings. Apps outside the busiest few of a reading count as 0 there.
private func totals(_ readings: ArraySlice<Reading>) -> [String: (cpu: Double, memory: Double, written: Int64)] {
    var sums: [String: (cpu: Double, memory: Double, written: Int64)] = [:]
    let n = Double(max(readings.count, 1))
    for r in readings {
        for a in r.apps {
            let old = sums[a.k] ?? (0, 0, 0)
            sums[a.k] = (old.cpu + a.c / n, old.memory + Double(a.m) / n, old.written + a.w)
        }
    }
    return sums
}

private func appName(_ key: String) -> String { AppShare(k: key, c: 0, m: 0, w: 0).name }

private func slowdowns(_ r: [Reading]) -> [HistoryEvent] {
    func stretches(_ slow: (Reading) -> Bool) -> [ClosedRange<Int>] {
        var found: [ClosedRange<Int>] = []
        for i in r.indices where slow(r[i]) {
            // A short breather doesn't end it, sleep or a missing stretch does.
            if let last = found.last, i - last.upperBound <= 3,
               (last.upperBound..<i).allSatisfy({ r[$0 + 1].date.timeIntervalSince(r[$0].date) <= EventRules.longGap }) {
                found[found.count - 1] = last.lowerBound...i
            } else { found.append(i...i) }
        }
        return found.filter { r[$0.upperBound].date.timeIntervalSince(r[$0.lowerBound].date) >= (EventRules.slowMinutes - 1) * 60 - 5 }
    }
    let memory = stretches { $0.pressure >= 2 }.map { range -> HistoryEvent in
        let top = totals(r[range]).max { $0.value.memory < $1.value.memory }
        let swapped = r[range].map(\.swap).max()! - r[range.lowerBound].swap
        var detail = top.map { "\(appName($0.key)) held the most memory, about \(formatBytes(Int64($0.value.memory)))." } ?? ""
        if swapped >= gb / 2 { detail += " macOS moved \(formatBytes(swapped)) of memory to the disk, which is much slower." }
        let critical = r[range].contains { $0.pressure >= 4 }
        return HistoryEvent(kind: .memory, start: r[range.lowerBound].date, end: r[range.upperBound].date,
                            title: critical ? "Memory ran out" : "Memory was tight", detail: detail, culprit: top?.key)
    }
    let processor = stretches { $0.cpu >= EventRules.busyCPU }.map { range -> HistoryEvent in
        let all = totals(r[range]), top = all.max { $0.value.cpu < $1.value.cpu }
        let average = r[range].map(\.cpu).reduce(0, +) / Double(range.count)
        // Processes of the system itself can't be read, so say so when the apps don't explain it.
        let explained = (top?.value.cpu ?? 0) >= average * 0.3
        let detail = explained
            ? "\(appName(top!.key)) used \(Int(top!.value.cpu.rounded()))% of the processor, out of \(Int(average.rounded()))% in all."
            : "It averaged \(Int(average.rounded()))%, with no single app behind most of it. macOS system work doesn't show up here."
        return HistoryEvent(kind: .processor, start: r[range.lowerBound].date, end: r[range.upperBound].date,
                            title: average >= flatOutCPU ? "The processor was flat out" : "The processor was working hard", detail: detail, culprit: explained ? top?.key : nil)
    }
    return memory + processor
}

private func spaceLosses(_ r: [Reading]) -> [HistoryEvent] {
    var events: [HistoryEvent] = []
    var from = 0, i = 0
    while i < r.count {
        while r[i].date.timeIntervalSince(r[from].date) > EventRules.spaceWindow { from += 1 }
        // The last moment with the most free space in the hour before.
        let peak = (from...i).max { (r[$0].free, $0) < (r[$1].free, $1) }!
        guard r[peak].free - r[i].free >= EventRules.spaceDrop else { i += 1; continue }
        // Follow it down until it hasn't fallen further for half an hour.
        var low = i, k = i + 1
        while k < r.count, r[k].date.timeIntervalSince(r[low].date) <= EventRules.spaceWindow / 2 {
            if r[k].free < r[low].free - gb / 5 { low = k }
            k += 1
        }
        let lost = r[peak].free - r[low].free
        let span = r[min(peak + 1, low)...low]
        let top = totals(span).max { $0.value.written < $1.value.written }
        let swapped = r[low].swap - r[peak].swap
        var detail: String, culprit: String?
        if swapped >= lost * 4 / 10 {
            detail = "\(formatBytes(swapped)) of it is swap: memory macOS moved to the disk. A restart gives it back."
        } else if let top, top.value.written >= lost * 3 / 10 {
            detail = "\(appName(top.key)) wrote \(formatBytes(top.value.written)) in that time, so it's the likely cause."
            culprit = top.key
        } else {
            detail = "No single app wrote enough to explain it. Disk Space shows what is big now."
        }
        events.append(HistoryEvent(kind: .space, start: r[peak].date, end: r[low].date,
                                   title: "\(formatBytes(lost)) of space disappeared", detail: detail, culprit: culprit))
        from = low
        i = low + 1
    }
    return events
}

private func drains(_ r: [Reading]) -> [HistoryEvent] {
    var events: [HistoryEvent] = []
    // While asleep: one reading before, one after.
    for i in r.indices.dropFirst() {
        guard let slept = r[i].slept, slept >= 3600, !r[i].onPower, !r[i - 1].onPower,
              let before = r[i - 1].battery, let after = r[i].battery else { continue }
        let lost = before - after
        if lost >= EventRules.sleepDrainPercent, Double(lost) / (slept / 3600) >= EventRules.sleepDrainPerHour {
            events.append(HistoryEvent(kind: .sleepBattery, start: r[i - 1].date, end: r[i].date,
                                       title: "Battery fell \(lost)% while asleep",
                                       detail: "From \(before)% to \(after)%. A sleeping Mac usually loses far less. Bluetooth devices and apps that keep waking it are common reasons.", culprit: nil))
        }
    }
    // In use: windows that lose too much, joined where they overlap.
    var spans: [ClosedRange<Int>] = []
    var j = 0
    for i in r.indices {
        j = max(j, i)
        while j + 1 < r.count, r[j].date.timeIntervalSince(r[i].date) < EventRules.drainWindow { j += 1 }
        guard r[j].date.timeIntervalSince(r[i].date) >= EventRules.drainWindow,
              let before = r[i].battery, let after = r[j].battery, before - after >= EventRules.drainPercent,
              (i...j).allSatisfy({ !r[$0].onPower }),
              (i..<j).allSatisfy({ r[$0 + 1].date.timeIntervalSince(r[$0].date) <= EventRules.longGap }) else { continue }
        if let last = spans.last, i <= last.upperBound { spans[spans.count - 1] = last.lowerBound...j } else { spans.append(i...j) }
    }
    for span in spans {
        let before = r[span.lowerBound].battery!, after = r[span.upperBound].battery!
        let hours = r[span.upperBound].date.timeIntervalSince(r[span.lowerBound].date) / 3600
        let top = totals(r[span]).filter { $0.key != "macOS" }.max { $0.value.cpu < $1.value.cpu }
        let busy = top.map { $0.value.cpu >= 5 } ?? false
        events.append(HistoryEvent(kind: .battery, start: r[span.lowerBound].date, end: r[span.upperBound].date,
                                   title: "Battery drained fast: \(before)% to \(after)%",
                                   detail: "That's \(Int((Double(before - after) / hours).rounded()))% an hour. "
                                       + (busy ? "\(appName(top!.key)) used the processor most, so it's the likely cause." : "No app was working hard, so a bright screen or a connected device is more likely."),
                                   culprit: busy ? top!.key : nil))
    }
    return events
}

/// Who did the most over some readings, for the week's summary.
func busiest(_ readings: [Reading], by value: (AppShare) -> Double, count: Int = 5) -> [(key: String, total: Double)] {
    var sums: [String: Double] = [:]
    for r in readings { for a in r.apps { sums[a.k, default: 0] += value(a) } }
    return sums.map { (key: $0.key, total: $0.value) }.filter { $0.total > 0 }.sorted { $0.total > $1.total }.prefix(count).map { $0 }
}

// MARK: - On disk

/// One file a day with a reading on each line, so saving only ever adds a line and a damaged
/// line costs one reading. Files older than a week are deleted.
struct HistoryStore {
    static let days = 7
    var folder = "\(home)/Library/Application Support/\(Bundle.main.bundleIdentifier ?? "local.diskhelper")/History"

    private static let dayName: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
    }

    func add(_ reading: Reading) {
        let path = "\(folder)/\(Self.dayName.string(from: reading.date)).jsonl"
        guard var line = try? JSONEncoder().encode(reading) else { return }
        line.append(10)
        if !FileManager.default.fileExists(atPath: path) {
            // Which apps you use is private: only this account can read it.
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            prune(now: reading.date)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    func prune(now: Date) {
        let oldest = Self.dayName.string(from: now.addingTimeInterval(-Double(Self.days) * 86400)) + ".jsonl"
        for file in files() where file < oldest { try? FileManager.default.removeItem(atPath: "\(folder)/\(file)") }
    }

    func load(since: Date) -> [Reading] {
        let decoder = JSONDecoder()
        let first = Self.dayName.string(from: since) + ".jsonl"
        return files().filter { $0 >= first }.flatMap { file in
            (FileManager.default.contents(atPath: "\(folder)/\(file)") ?? Data()).split(separator: 10)
                .compactMap { try? decoder.decode(Reading.self, from: Data($0)) }
        }
        .filter { $0.date >= since }
        .sorted { $0.date < $1.date }
    }

    func deleteAll() { for file in files() { try? FileManager.default.removeItem(atPath: "\(folder)/\(file)") } }
}

// MARK: - Recording

/// Each app's share since the last reading, keeping only the busiest few in each respect.
/// `coreSeconds` is processor time that went by on all cores together.
func appShares(previous: [pid_t: ProcSample], current: [pid_t: ProcSample], coreSeconds: Double) -> [AppShare] {
    var all: [String: AppShare] = [:]
    let seconds = coreSeconds / Double(ProcessInfo.processInfo.activeProcessorCount)
    for (pid, now) in current {
        let before = now.since(previous[pid], seconds: seconds)
        let key = owner(of: now.path).key
        var share = all[key] ?? AppShare(k: key, c: 0, m: 0, w: 0)
        share.c += Double(now.cpuNanos - before.cpuNanos) / 1e9 / max(coreSeconds, 1) * 100
        share.m += Int64(clamping: now.footprint)
        share.w += Int64(clamping: now.written - before.written)
        all[key] = share
    }
    let list = Array(all.values)
    let keep = Set(list.sorted { $0.c > $1.c }.prefix(4).map(\.k) + list.sorted { $0.m > $1.m }.prefix(4).map(\.k)
        + list.sorted { $0.w > $1.w }.prefix(3).map(\.k))
    return list.filter { keep.contains($0.k) }.sorted { $0.c > $1.c }.map {
        AppShare(k: $0.k, c: ($0.c * 10).rounded() / 10, m: $0.m, w: $0.w)
    }
}

@MainActor
final class Recorder: ObservableObject {
    static let shared = Recorder()
    static let setting = "history"
    @Published private(set) var readings: [Reading] = []
    @Published private(set) var events: [HistoryEvent] = []
    @Published private(set) var loaded = false

    private let store = HistoryStore()
    private let queue = DispatchQueue(label: "history", qos: .utility)
    private var timer: Timer?
    private var last: (date: Date, ticks: (busy: UInt64, total: UInt64), processes: [pid_t: ProcSample])?
    private var busy = false

    /// Follows the setting: records while it's on, stops when it's switched off.
    func update() {
        if UserDefaults.standard.object(forKey: Self.setting) as? Bool ?? true {
            guard timer == nil else { return }
            record()
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.record() }
            }
            timer?.tolerance = 5
        } else {
            timer?.invalidate()
            timer = nil
            last = nil
        }
    }

    private func record() {
        guard !busy else { return }
        busy = true
        let last = self.last, store = self.store
        queue.async {
            let now = Date(), ticks = cpuTicks(), processes = sampleProcesses()
            var reading: Reading?
            // The first look only sets the starting point. Counters that went backwards are skipped.
            if let last, ticks.total > last.ticks.total, ticks.busy >= last.ticks.busy {
                let total = Double(ticks.total - last.ticks.total)
                let memory = memorySummary(), battery = readBattery()
                let gap = now.timeIntervalSince(last.date)
                reading = Reading(date: now, cpu: min((Double(ticks.busy - last.ticks.busy) / total * 1000).rounded() / 10, 100),
                                  memory: (Double(memory.used) / Double(max(memory.total, 1)) * 1000).rounded() / 1000,
                                  pressure: memory.pressure, swap: swapSpace().used, free: currentDiskSpace().free,
                                  battery: battery?.percent, onPower: battery?.onPower ?? true,
                                  slept: gap > EventRules.longGap ? gap : nil,
                                  // The kernel counts 100 ticks a second for each core, and none during sleep.
                                  apps: appShares(previous: last.processes, current: processes, coreSeconds: total / 100))
                store.add(reading!)
            }
            let saved = reading
            Task { @MainActor in
                self.busy = false
                self.last = (now, ticks, processes)
                if let saved, self.loaded { self.show(self.readings + [saved]) }
            }
        }
    }

    /// Reads the saved week; called when the History tab opens.
    func load() {
        guard !sample else { return }
        queue.async {
            let readings = self.store.load(since: Date().addingTimeInterval(-Double(HistoryStore.days) * 86400))
            Task { @MainActor in self.show(readings) }
        }
    }

    /// Lets go of the week's readings when nobody is looking.
    func unload() { loaded = false; readings = []; events = [] }

    private func show(_ list: [Reading]) {
        let cutoff = Date().addingTimeInterval(-Double(HistoryStore.days) * 86400)
        let list = list.filter { $0.date >= cutoff }
        queue.async {
            let events = findEvents(list)
            Task { @MainActor in self.readings = list; self.events = events; self.loaded = true }
        }
    }

    func deleteAll() {
        queue.async { self.store.deleteAll() }
        readings = []
        events = []
    }

    private var sample = false
    /// Shows made-up readings, for the website's screenshots.
    func use(_ list: [Reading]) { sample = true; readings = list; events = findEvents(list); loaded = true }
}
