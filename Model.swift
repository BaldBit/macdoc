import Combine
// App state: disk numbers, measurements, selection and the cleaning run.

import AppKit
import SwiftUI

let gb: Int64 = 1_000_000_000

/// Free space that counts as low: 6% of the disk, but at least 10 GB (macOS needs room to work)
/// and at most 25 GB (a big disk isn't in trouble with that much left).
func lowSpaceLimit(disk: Int64) -> Int64 {
    min(max(Int64((Double(disk) * 0.06 / Double(gb)).rounded()), 10), 25) * gb
}
let warnBelow = lowSpaceLimit(disk: currentDiskSpace().total)
let autoCleanBelow = warnBelow * 4 / 3 / gb * gb
let tightBelow = warnBelow * 2

/// Swap worth warning about: half the Mac's memory, between 4 and 16 GB.
func swapLimit(memory: UInt64) -> Double { min(max(Double(memory) / 1_073_741_824 / 2, 4), 16) }
let swapWarnGB = swapLimit(memory: ProcessInfo.processInfo.physicalMemory)
let uptimeWarnDays = 5.0

enum StepStatus {
    case waiting, running
    case finished(Outcome)
}

struct Step: Identifiable {
    let item: Item
    var status: StepStatus = .waiting
    var freed: Int64 = 0
    var id: String { item.id }
}

struct CleanRun {
    var steps: [Step]
    let startFree: Int64
    let automatic: Bool
    /// Space that really came back, whatever macOS could have cleared by itself.
    var freed: Int64 = 0
    var finished = false

    var progress: Double {
        let done = steps.filter { if case .finished = $0.status { return true }; return false }.count
        let running = steps.contains { if case .running = $0.status { return true }; return false }
        return (Double(done) + (running ? 0.4 : 0)) / Double(max(steps.count, 1))
    }

    var currentIndex: Int {
        steps.firstIndex { if case .running = $0.status { return true }; return false } ?? steps.count
    }
}

/// Asks before several things go at once: how many, how big, which ones and what it means.
/// Return cancels, so a stray key press deletes nothing.
@MainActor
func confirmAll(_ title: String, _ files: [(name: String, bytes: Int64)], _ info: String, button: String) -> Bool {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    let named = files.prefix(10).map { "• \($0.name) (\(formatBytes($0.bytes)))" } + (files.count > 10 ? ["and \(files.count - 10) more"] : [])
    alert.informativeText = info + (named.isEmpty ? "" : "\n\n" + named.joined(separator: "\n"))
    let go = alert.addButton(withTitle: button)
    go.hasDestructiveAction = true
    go.keyEquivalent = ""
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
    return alert.runModal() == .alertFirstButtonReturn
}

/// Says which things couldn't go, and why.
@MainActor
func tellStayed(_ stayed: [(name: String, why: String)]) {
    guard !stayed.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = stayed.count == 1 ? "“\(stayed[0].name)” couldn't go completely" : "\(stayed.count) couldn't go completely"
    alert.informativeText = stayed.prefix(10).map { "\($0.name): \($0.why)" }.joined(separator: "\n")
    alert.runModal()
}

let trashNote = "They go to the Trash, so you can put them back until you empty it. The space is freed once the Trash is emptied."

/// Moves files to the Trash and says which stayed.
func trashFiles(_ paths: [String]) -> [(path: String, why: String)] {
    paths.compactMap { path in
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil); return nil }
        catch { return (path, error.localizedDescription) }
    }
}

@MainActor
final class Model: ObservableObject {
    /// Free space as System Settings counts it: with what macOS clears by itself when room is needed.
    @Published var free: Int64 = 0
    private var clearable: Int64 = 0
    private var clearableRead = Date.distantPast
    @Published var total: Int64 = 0
    @Published var swapGB = 0.0
    @Published var uptimeDays = 0.0
    @Published var sizes: [String: Measurement] = [:]
    @Published var review: [ReviewSpot] = []
    /// The items for things this Mac has; most people never see the developer ones.
    @Published var shownItems = items.filter { $0.isHere() }

    /// Moves one listed file to the Trash after asking. It can be put back from the Trash.
    func confirmTrash(_ file: ReviewFile) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(file.name)”?"
        alert.informativeText = "It goes to the Trash (\(formatBytes(file.bytes))). You can put it back from the Trash until you empty it; the space is freed once the Trash is emptied."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: file.path), resultingItemURL: nil)
            log("Moved to Trash: \(short(file.path)) (\(formatBytes(file.bytes)))")
            diskChangedAt = Date()
            dropFromReview(file)
        } catch {
            log("Couldn't move \(short(file.path)) to the Trash: \(error.localizedDescription)")
        }
    }
    /// Files on their way out, by path: their rows show it.
    @Published var removing: Set<String> = []

    /// Moves everything a review card lists to the Trash, after asking.
    func confirmTrashAll(_ spot: ReviewSpot) {
        let files = spot.deletable, apps = files.contains { $0.app != nil }
        guard !files.isEmpty, removing.isEmpty else { return }
        let size = formatBytes(files.reduce(0) { $0 + $1.bytes }), count = "\(files.count) \(apps ? "app" : "file")\(files.count == 1 ? "" : "s")"
        var info = "\(size) in all. " + trashNote
        if apps { info += " Their settings and saved data go too, and macOS may ask for your password for some. To choose what each one takes with it, uninstall it on its own." }
        if spot.id == "downloads" { info += " Folders, libraries and the rest of Downloads stay." }
        guard confirmAll(apps ? "Uninstall all \(count)?" : "Move \(count) to the Trash?", files.map { ($0.name, $0.bytes) }, info,
                         button: apps ? "Uninstall All" : "Move All to Trash") else { return }
        removing = Set(files.map(\.path))
        Task.detached {
            let all = apps ? installedApps() : []
            var stayed: [(name: String, why: String)] = []
            for file in files {
                var bytes = file.bytes, problem: String?, went = true
                if let app = file.app { (went, bytes, problem) = uninstall(app, bytes: file.bytes, among: all) }
                else { problem = trashFiles([file.path]).first?.why; went = problem == nil }
                if let problem { stayed.append((file.name, problem)) }
                let moved = bytes, why = problem, gone = went
                await MainActor.run {
                    self.removing.remove(file.path)
                    if let why { self.log("Couldn't move all of \(short(file.path)) to the Trash: \(why)") }
                    guard gone else { return }
                    self.log("\(file.app == nil ? "Moved to Trash" : "Uninstalled"): \(short(file.path)) (\(formatBytes(moved)))")
                    self.diskChangedAt = Date()
                    self.dropFromReview(file)
                }
            }
            let left = stayed
            await MainActor.run { tellStayed(left) }
        }
    }

    /// Deletes one of an item's folders after asking. Goes through the item's own cleaning, which
    /// checks again: a cache whose app is open by now stays.
    func confirmDelete(_ file: ReviewFile, of item: Item) {
        guard !isCleaning, removing.isEmpty,
              confirmAll(file.parts.isEmpty ? "Delete “\(file.name)”?" : "Delete \(file.parts.joined(separator: " and ")) from “\(file.name)”?", [],
                         "\(formatBytes(file.bytes)) in \(short(file.path)).\(file.parts.isEmpty ? "" : " The rest of the project stays.")\n\n\(item.after)\n\nIt's deleted right away, not moved to the Trash.",
                         button: "Delete") else { return }
        removing = [file.path]
        Task.detached {
            let outcome = item.clean([file.path])
            await MainActor.run {
                self.removing = []
                self.log("\(item.title), \(short(file.path)): \(outcome.text)")
                guard case .done = outcome else { tellStayed([(file.name, outcome.text)]); return }
                withAnimation(.spring(duration: 0.5)) {
                    self.sizes[item.id]?.files.removeAll { $0 == file }
                    self.sizes[item.id]?.folders.remove(file.path)
                    self.sizes[item.id]?.bytes -= file.bytes
                }
                self.refreshQuick()
                self.diskChangedAt = Date()
            }
        }
    }

    /// Cleans one whole item after asking, and says whether it started.
    func confirmDeleteAll(of item: Item) -> Bool {
        guard !isCleaning, removing.isEmpty, let measured = sizes[item.id] else { return false }
        guard confirmAll("Delete everything listed under \(item.title)?", measured.files.map { ($0.name, $0.bytes) },
                         "\(formatBytes(measured.bytes))\(measured.files.isEmpty ? measured.note.map { " (\($0))" } ?? "" : " in all").\n\n\(item.removes)\n\n\(item.after)\n\nIt's deleted right away, not moved to the Trash.",
                         button: "Delete All") else { return false }
        clean([item], automatic: false)
        return true
    }

    /// Takes a removed file off the cards, and its size off the folder it was in.
    func dropFromReview(_ file: ReviewFile) {
        withAnimation(.spring(duration: 0.5)) {
            for i in review.indices where review[i].files.contains(file) || review[i].openPath.map({ file.path.hasPrefix($0 + "/") }) == true {
                review[i].files.removeAll { $0 == file }
                review[i].bytes = review[i].bytes.map { max($0 - file.bytes, 0) }
            }
            review.removeAll { foundForReview.contains($0.id) && $0.files.isEmpty }
        }
    }
    @Published var hasFullDiskAccess = fullDiskAccess
    @Published var scanning = false
    @Published var selected: Set<String> = []
    @Published var showConfirm = false
    @Published var run: CleanRun?
    @Published var recent: [String] = []
    private var lastScan = Date.distantPast
    /// When MacDoc last removed something, so anything measured before that is measured again.
    /// Saved, because the Disk Space tab keeps its numbers between launches.
    @Published var diskChangedAt = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "diskChangedAt")) {
        didSet { defaults.set(diskChangedAt.timeIntervalSince1970, forKey: "diskChangedAt") }
    }
    private var selectionSet = false
    private var timer: Timer?
    private var poller: Timer?
    private var vpnTimer: Timer?
    /// The VPNs set up on this Mac, checked every 5 seconds.
    @Published var vpns: [VPNService] = []
    /// A VPN that didn't connect from MacDoc (it may need its own app to sign in).
    @Published var vpnTrouble: VPNService?
    /// The tab a menu bar panel wants the window to open on.
    @Published var askedTab: Tab?
    /// nil when no VPN is set up; otherwise whether at least one is connected.
    var vpnConnected: Bool? { vpns.isEmpty ? nil : vpns.contains { $0.status == "Connected" } }

    var defaults: UserDefaults { .standard }

    /// Keeps the menu bar items' hover texts up to date.
    private var toolTipWatch: AnyCancellable?

    init() {
        defaults.register(defaults: ["autoClean": true, "menuBar": true, "menuBarCPU": false,
                                     "menuBarMemory": true, "menuBarDisk": true, "menuBarVPN": true,
                                     "menuBarValues": true, "menuBarUtilities": true])
        toolTipWatch = objectWillChange
            .debounce(for: .seconds(0.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { if let self { setMenuBarToolTips(self.menuBarToolTip, utilities: self.utilitiesToolTip) } }
            }
        recent = Array(((try? String(contentsOfFile: logFile, encoding: .utf8)) ?? "")
            .split(separator: "\n").suffix(8).reversed().map(String.init))
        refreshQuick()
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
        checkVPN()
        vpnTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkVPN(); self?.refreshFree() }
        }
    }

    /// Keeps the menu bar ring and the window true whatever frees or fills the disk, such as
    /// emptying the Trash in Finder. Small changes are skipped, since each one redraws the window.
    private func refreshFree() {
        // Swap shrinks over a few minutes after big apps quit.
        let swap = Double(swapSpace().used) / 1_073_741_824
        if abs(swap - swapGB) >= 0.25 { swapGB = swap }
        if Date().timeIntervalSince(clearableRead) >= 60 {
            clearableRead = Date()
            Task.detached { let bytes = clearableSpace(); await MainActor.run { self.clearable = bytes } }
        }
        let now = currentDiskSpace()
        guard now.total > 0, !isCleaning, abs(now.free + clearable - free) >= 50_000_000 else { return }
        free = now.free + clearable
        total = now.total
    }

    /// For the shield in the menu bar.
    func checkVPN() {
        Task.detached {
            let vpns = listVPNs()
            await MainActor.run { if self.vpns != vpns { withAnimation { self.vpns = vpns } } }
        }
    }

    /// Connects or disconnects a VPN, then watches until it settles.
    func toggleVPN(_ vpn: VPNService) {
        vpnTrouble = nil
        let turnOn = !vpn.isOn
        Task.detached {
            sh("scutil --nc \(turnOn ? "start" : "stop") \(q(vpn.id))")
            // VPN apps that need a sign-in won't connect from here.
            for _ in 0..<6 {
                try? await Task.sleep(for: .seconds(1))
                let vpns = listVPNs()
                await MainActor.run { withAnimation { self.vpns = vpns } }
                if let now = vpns.first(where: { $0.id == vpn.id }), now.isOn == turnOn, !now.busy { return }
            }
            if turnOn { await MainActor.run { withAnimation { self.vpnTrouble = vpn } } }
        }
    }

    // MARK: Numbers

    var used: Double { total > 0 ? Double(total - free) / Double(total) : 0 }
    var lowSpace: Bool { total > 0 && free < warnBelow }
    var healthColor: Color { free < warnBelow ? .red : free < tightBelow ? .orange : .green }
    var cleanable: Int64 { items.reduce(0) { $0 + (sizes[$1.id]?.bytes ?? 0) } }
    /// Apps and installers found for you to look through.
    var reviewBytes: Int64 { review.filter { foundForReview.contains($0.id) }.reduce(0) { $0 + ($1.bytes ?? 0) } }
    var selectedItems: [Item] { items.filter { selected.contains($0.id) && (sizes[$0.id]?.bytes ?? 0) > 0 } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + (sizes[$1.id]?.bytes ?? 0) } }
    var isCleaning: Bool { run.map { !$0.finished } ?? false }

    var advice: (title: String, text: String, quitApps: Bool)? {
        if swapGB >= swapWarnGB {
            return ("Your apps need more memory than your Mac has",
                    String(format: "%.0f GB of memory is swapped to disk. Quit big apps to get it back; restarting also works.", swapGB), true)
        }
        if uptimeDays >= uptimeWarnDays {
            return ("Restart recommended", String(format: "Running for %.0f days. A restart clears swap before it grows.", uptimeDays), false)
        }
        return nil
    }

    func refreshQuick() {
        let access = checkFullDiskAccess()
        if access != fullDiskAccess {
            fullDiskAccess = access
            hasFullDiskAccess = access
            diskChangedAt = Date()   // more (or less) can be measured now
            scan()
        }
        let space = currentDiskSpace()
        clearable = clearableSpace()
        clearableRead = Date()
        free = space.free + clearable
        total = space.total
        swapGB = Double(swapSpace().used) / 1_073_741_824
        uptimeDays = daysSinceBoot()
    }

    /// Measures every item in the background.
    func scan() {
        guard !scanning else { return }
        scanning = true
        let began = Date()
        Task.detached {
            var results: [String: Measurement] = [:]
            var spots: [ReviewSpot] = []
            // Last to first, so node_modules and pnpm, the slowest, start early instead of finishing alone.
            let here = items.filter { $0.isHere() }
            let jobs: [Item?] = here.reversed() + [nil]   // nil: the places to review yourself
            await inParallel(jobs, { job in (job?.measure(), job == nil ? measureReviewSpots() : []) }) { job, result in
                if let job { results[job.id] = result.0 } else { spots = result.1 }
            }
            let found = spots
            let measured = results
            await MainActor.run {
                // Not animated: rows change lists and order, and would slide over each other.
                self.sizes = measured
                self.shownItems = here
                self.review = found
                if !self.selectionSet {
                    self.selected = Set(items.filter { $0.auto && (measured[$0.id]?.bytes ?? 0) > 0 }.map(\.id))
                    self.selectionSet = true
                }
                self.scanning = false
                self.lastScan = began
            }
        }
    }

    /// Measures again if the figures are old, but never under an open confirmation or a running
    /// clean, which work from the figures on screen.
    func scanIfStale() {
        guard !showConfirm, !isCleaning else { return }
        refreshQuick()
        if Date().timeIntervalSince(lastScan) > 600 || diskChangedAt > lastScan { scan() }
    }

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func selectSafe() {
        selected = Set(items.filter { $0.safety != .manual && (sizes[$0.id]?.bytes ?? 0) > 0 }.map(\.id))
    }

    // MARK: Log

    func log(_ line: String) {
        let entry = "\(Date().formatted(date: .abbreviated, time: .shortened))  \(line)"
        withAnimation { recent.insert(entry, at: 0) }
        recent = Array(recent.prefix(8))
        if !exists(logFile) { FileManager.default.createFile(atPath: logFile, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: logFile) {
            handle.seekToEndOfFile()
            handle.write(Data((entry + "\n").utf8))
            try? handle.close()
        }
    }

    // MARK: Cleaning

    /// Cleans the given items one after another, updating `run` as it goes.
    func clean(_ list: [Item], automatic: Bool) {
        guard !isCleaning, !list.isEmpty else { return }
        showConfirm = false
        // What the confirmation listed: anything found since then stays.
        let reviewed = automatic ? nil : sizes.mapValues(\.folders)
        run = CleanRun(steps: list.map { Step(item: $0) }, startFree: currentDiskSpace().free, automatic: automatic)
        if automatic { log("Auto-clean started: \(formatBytes(free)) free") }
        // Watch free space grow while cleaning.
        poller = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let now = currentDiskSpace().free
                withAnimation(.snappy) {
                    self.free = now + self.clearable
                    if let start = self.run?.startFree { self.run?.freed = max(now - start, 0) }
                }
            }
        }
        Task.detached {
            for (index, item) in list.enumerated() {
                await MainActor.run { withAnimation(.spring) { self.run?.steps[index].status = .running } }
                let before = currentDiskSpace().free
                let outcome = item.clean(reviewed.map { $0[item.id] ?? [] })
                let freed = max(currentDiskSpace().free - before, 0)
                await MainActor.run {
                    withAnimation(.spring(duration: 0.5, bounce: 0.4)) {
                        self.run?.steps[index].status = .finished(outcome)
                        self.run?.steps[index].freed = freed
                    }
                    self.log("\(automatic ? "Auto: " : "")\(item.title): \(outcome.text)")
                }
            }
            await MainActor.run { self.finishRun() }
        }
    }

    private func finishRun() {
        poller?.invalidate()
        poller = nil
        refreshQuick()
        diskChangedAt = Date()
        guard var finished = run else { return }
        finished.finished = true
        finished.freed = max(currentDiskSpace().free - finished.startFree, 0)
        withAnimation(.spring) { run = finished }
        log("Freed about \(formatBytes(finished.freed)), \(formatBytes(free)) free")
        // Docker may have taken the front while it started and quit; bring the result back.
        if !finished.automatic { NSApp.activate(ignoringOtherApps: true) }
        selected.subtract(finished.steps.map(\.id))
        scan()
        if finished.automatic {
            if lowSpace { notify("Still low on space", "\(formatBytes(free)) free after cleaning. Open MacDoc for more.") }
            // Nobody asked for this run, so don't leave its summary on screen.
            Task { try? await Task.sleep(for: .seconds(6)); if self.run?.automatic == true { self.dismissRun() } }
        }
    }

    /// Empties the Trash after asking, since that can't be undone.
    func confirmEmptyTrash() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Empty the Trash?"
        alert.informativeText = "Everything in the Trash is deleted for good. This can't be undone."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let before = currentDiskSpace().free
        Task.detached {
            let outcome = emptyTrash()
            await MainActor.run {
                self.refreshQuick()
                self.diskChangedAt = Date()
                self.scanIfStale()
                self.log("Trash: \(outcome.text), freed about \(formatBytes(max(currentDiskSpace().free - before, 0)))")
            }
        }
    }

    func dismissRun() {
        guard !isCleaning else { return }
        withAnimation(.spring) { run = nil }
    }

    /// Every 30 minutes: auto-clean when space is low (at most once a day), and warn about swap.
    func tick() {
        refreshQuick()
        let now = Date().timeIntervalSince1970
        if autoCleanDue(defaults, free: free, total: total, now: now), !isCleaning {
            defaults.set(now, forKey: "lastAutoClean")
            clean(items.filter { $0.auto && $0.isHere() }, automatic: true)
        } else if lowSpace, now - defaults.double(forKey: "lastLowWarning") > 86400 {
            defaults.set(now, forKey: "lastLowWarning")
            notify("Low on space", "\(formatBytes(free)) free. Open MacDoc in the menu bar.")
        }
        if let advice, now - defaults.double(forKey: "lastRestartWarning") > 86400 {
            defaults.set(now, forKey: "lastRestartWarning")
            notify(advice.title, advice.text)
        }
    }
}

/// Whether the schedule may clean now. Not before the welcome screen is finished: until then nobody
/// has seen the choice, which starts switched on.
func autoCleanDue(_ defaults: UserDefaults, free: Int64, total: Int64, now: TimeInterval) -> Bool {
    defaults.bool(forKey: "onboarded") && defaults.bool(forKey: "autoClean") && total > 0 && free < autoCleanBelow
        && now - defaults.double(forKey: "lastAutoClean") > 86400
}

func notify(_ title: String, _ body: String) {
    let script = "display notification \"\(body.replacingOccurrences(of: "\"", with: "'"))\" with title \"MacDoc\" subtitle \"\(title)\""
    // Not on the main thread: starting a command there freezes the window for a moment.
    DispatchQueue.global().async { sh("osascript -e \(q(script))") }
}
