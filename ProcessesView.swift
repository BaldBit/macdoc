// The Memory & Processor tab: a plain-language version of Activity Monitor.

import AppKit
import SwiftUI

struct ProcessesView: View {
    @ObservedObject var monitor: ProcessMonitor
    let swapGB: Double

    var memoryUsed: Double { Double(monitor.memory.used) / Double(max(monitor.memory.total, 1)) }

    var pressure: (label: String, color: Color, advice: String) {
        switch monitor.memory.pressure {
        case 4: return ("Memory is overloaded", .red, "Your Mac is slowing down. Quit one of the big apps below.")
        case 2: return ("Memory is tight", .orange, "Quitting an app you aren't using will help.")
        default: return ("Memory is fine", .green, "There's room for what you're running.")
        }
    }

    var cpuLabel: (String, Color) {
        switch monitor.cpuBusy {
        case ..<40: return ("Processor is relaxed", .green)
        case ..<80: return ("Processor is busy", .orange)
        case ..<flatOutCPU: return ("Processor is working hard", .orange)
        default: return ("Processor is flat out", .red)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.cards) {
            summary
            appList
        }
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // MARK: Summary

    var summary: some View {
        HStack(spacing: Gap.cards) {
            gauge(value: memoryUsed, tint: pressure.color, big: formatBytes(Int64(monitor.memory.used)),
                  small: "of \(formatBytes(Int64(monitor.memory.total))) memory", title: pressure.label, text: pressure.advice)
            gauge(value: monitor.cpuBusy / 100, tint: cpuLabel.1, big: "\(Int(monitor.cpuBusy.rounded()))%",
                  small: "of processor in use", title: cpuLabel.0,
                  text: monitor.cpuBusy < 40 ? "Plenty of power to spare." : busiestApps(monitor.apps, busy: monitor.cpuBusy))
            VStack(alignment: .leading, spacing: 4) {
                Text("Swap").font(.strong).foregroundStyle(swapGB >= swapWarnGB ? .orange : .blue)
                Text(swapGB < 0.05 ? "None" : String(format: "%.1f GB", swapGB)).font(.figureMedium)
                Text("Memory moved to your disk when apps need more than there is. Quitting big apps clears it.")
                    .font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Compressed: \(formatBytes(Int64(monitor.memory.compressed)))").font(.note).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .panel()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func gauge(value: Double, tint: Color, big: String, small: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Ring(value: min(max(value, 0), 1), tint: tint, lineWidth: 9)
                RollingText(text: "\(Int((value * 100).rounded()))%", size: FigureSize.small)
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.strong).foregroundStyle(tint)
                RollingText(text: big, size: FigureSize.medium)
                Text(small).font(.note).foregroundStyle(.secondary)
                Text(text).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }

    // MARK: App list

    var appList: some View {
        var list = monitor.sorted
        // Only by processor: how much memory these use can't be read.
        if monitor.sort == .cpu, monitor.unlisted >= 0.05 {
            list.insert(.unlisted(monitor.unlisted), at: list.firstIndex { $0.cpu < monitor.unlisted } ?? list.count)
        }
        return VStack(alignment: .leading, spacing: Gap.medium) {
            SectionTitle(title: "Apps using your Mac", detail: "Each app's helper processes are added up, so one app is one row.") {
                if !monitor.started { ProgressView().controlSize(.small) }
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                    .help("Memory is what Activity Monitor calls “Memory”. Processor is the share of your whole processor over the last 2 seconds. Some macOS processes run as another user and can't be read without an administrator password: their processor use is one row, and their memory isn't listed.")
                SortMenu(selection: $monitor.sort.animation(.spring(duration: 0.5)), options: ProcessMonitor.Sort.options)
            }
            Paged(items: list, size: 8, resetOn: monitor.sort) { app in
                AppRow(app: app, totalMemory: monitor.memory.total, highlight: monitor.sort) { confirmQuit(app) }
            }
        }
    }

    func confirmQuit(_ app: AppUsage) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Quit \(app.name)?"
        alert.informativeText = app.isApp
            ? "\(app.name) is asked to quit normally, so it can still ask you to save your work. This frees about \(formatBytes(Int64(app.memory)))."
            : "This stops \(app.pids.count) “\(app.name)” process\(app.pids.count == 1 ? "" : "es") (\(app.subtitle)). Anything they were doing, such as a dev server, stops."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { monitor.quit(app) }
    }
}

extension AppUsage {
    static func unlisted(_ cpu: Double) -> AppUsage {
        AppUsage(id: "unlisted", name: "macOS and short-lived programs",
                 subtitle: "Protected parts of macOS, such as the screen and Spotlight, and programs that just ended",
                 icon: NSImage(systemSymbolName: "gearshape.2.fill", accessibilityDescription: nil) ?? NSImage(),
                 isApp: false, isSystem: true, pids: [], memory: 0, cpu: cpu)
    }
    var isUnlisted: Bool { id == "unlisted" }
}

struct AppRow: View {
    let app: AppUsage
    let totalMemory: UInt64
    let highlight: ProcessMonitor.Sort
    let onQuit: () -> Void

    var memoryColor: Color {
        let share = Double(app.memory) / Double(max(totalMemory, 1))
        return share > 0.2 ? .red : share > 0.08 ? .orange : .blue
    }

    var cpuColor: Color { app.cpu > 50 ? .red : app.cpu > 15 ? .orange : .green }

    var body: some View {
        HStack(spacing: Gap.medium) {
            Image(nsImage: app.icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 32, height: 32)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.strong).lineLimit(1)
                Text(subtitle).font(.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            if !app.isUnlisted {
                meter(title: "Memory", value: formatBytes(Int64(app.memory)),
                      fraction: Double(app.memory) / Double(max(totalMemory, 1)) * 2.5, tint: memoryColor, bold: highlight == .memory)
            }
            meter(title: "Processor", value: String(format: "%.1f%%", app.cpu),
                  fraction: app.cpu / 100, tint: cpuColor, bold: highlight == .cpu)

            Group {
                if app.isSystem {
                    Text("macOS").font(.note).foregroundStyle(.secondary)
                } else {
                    Button("Quit", action: onQuit).controlSize(.small).accessibilityLabel("Quit \(app.name)")
                }
            }
            .frame(width: 56)
        }
        .rowCard()
    }

    var subtitle: String {
        if app.isUnlisted { return app.subtitle }
        let count = "\(app.pids.count) process\(app.pids.count == 1 ? "" : "es")"
        return app.subtitle.isEmpty ? count : "\(count) · \(app.subtitle)"
    }

    func meter(title: String, value: String, fraction: Double, tint: Color, bold: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.note).foregroundStyle(.secondary)
                RollingText(text: value, size: FigureSize.small, weight: bold ? .bold : .regular)
            }
            GlowBar(value: min(fraction, 1), tint: tint, height: 5)
        }
        .frame(width: 170)
    }
}

// MARK: - Free up memory

/// Lists the apps you can quit to free memory, the ones you've left alone ticked,
/// quits the ones you choose (each can still ask to save) and says what came back.
struct FreeMemorySection: View {
    @ObservedObject var monitor: ProcessMonitor
    /// Cards above the tabs; each one leaves less room for the lists.
    var warnings = 0
    @State private var candidates: [BoostCandidate] = []
    @State private var chosen: Set<String> = []
    @State private var loaded = false
    @State private var quitting = false
    @State private var result: (freed: UInt64, stillOpen: [String])?
    /// Quit from here; their tips stay, for when they're opened again.
    @State private var closed: [AppUsage] = []

    var chosenBytes: UInt64 { candidates.filter { chosen.contains($0.id) }.reduce(0) { $0 + $1.app.memory } }

    var body: some View {
        let tips = memoryTips(monitor.apps + closed.filter { app in !monitor.apps.contains { $0.id == app.id } })
        VStack(alignment: .leading, spacing: Gap.medium) {
            header
            if let result { outcome(result) }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if candidates.isEmpty {
                Text("No open app is using much memory.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            }
            HStack(alignment: .top, spacing: Gap.cards) {
                if !candidates.isEmpty {
                    let rows = [6, 4, 3][warnings] - (result == nil ? 0 : 1)
                    Paged(items: candidates, size: tips.isEmpty ? rows * 2 : rows, columns: tips.isEmpty ? 2 : 1, spacing: Gap.small) { row($0) }
                        .disabled(quitting)
                }
                if !tips.isEmpty {
                    VStack(alignment: .leading, spacing: Gap.medium) {
                        SectionTitle(title: "Make big apps use less", detail: "macOS can't limit an app's memory, but these settings help.") {}
                        Paged(items: tips, size: warnings == 0 ? 2 : 1) { MemoryTipRow(tip: $0) }
                    }
                    .panel()
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: quitting)
        .onAppear {
            // Opened from another tab, the last readings can be old: wait for fresh ones.
            if monitor.isRunning, monitor.started { update(monitor.apps) }
            monitor.start()
        }
        .onReceive(monitor.$apps.dropFirst()) { update($0) }
        .onDisappear { monitor.stop() }
    }

    private var header: some View {
        let tight = monitor.memory.pressure >= 2
        let count = "\(chosen.count) app\(chosen.count == 1 ? "" : "s")"
        return SectionTitle(title: tight ? "Memory is tight. Quit apps you aren't using" : "Quit apps you aren't using", detail: note) {
            if quitting { ProgressView().controlSize(.small) }
            Button { quitChosen() } label: {
                Text(quitting ? "Asking \(count) to quit…" : chosen.isEmpty ? "Choose apps to quit"
                     : "Quit \(count) · frees about \(formatBytes(Int64(chosenBytes)))")
            }
            .buttonStyle(PrimaryButtonStyle(colors: tight ? .warning : nil))
            .disabled(chosen.isEmpty || quitting)
        }
    }

    private var note: String {
        if quitting { return "If one asks to save your work, answer it and it will finish quitting." }
        if candidates.contains(where: tooSoon) {
            return "MacDoc opened \(AppUseTracker.shared.since.formatted(.relative(presentation: .named))), so it can't tell yet which apps you've left alone. Tick the ones you don't need."
        }
        return "Apps you haven't used for 30 minutes are ticked. Each one quits normally, so it can ask you to save first."
    }

    private func outcome(_ r: (freed: UInt64, stillOpen: [String])) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Gap.small) {
            Image(systemName: r.freed > 0 ? "checkmark.circle.fill" : "hourglass").foregroundStyle(r.freed > 0 ? .green : .orange)
            Text(r.freed > 0 ? "Freed about \(formatBytes(Int64(r.freed)))." : "Nothing freed yet.").font(.strong)
            if !r.stillOpen.isEmpty {
                Text("Still open: \(r.stillOpen.joined(separator: ", ")). Check whether \(r.stillOpen.count == 1 ? "it is" : "they are") asking to save something.")
                    .font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .transition(.opacity)
    }

    private func row(_ c: BoostCandidate) -> some View {
        // The label is drawn beside the box, not in it: a checkbox lines up with
        // its label's first line of text, too high for a row with an icon.
        HStack(spacing: Gap.medium) {
            Toggle("\(c.app.name), \(formatBytes(Int64(c.app.memory)))",
                   isOn: Binding(get: { chosen.contains(c.id) }, set: { _ in toggle(c) }))
                .toggleStyle(.checkbox).labelsHidden()
            Image(nsImage: c.app.icon).resizable().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.app.name).font(.strong).lineLimit(1)
                if let used = lastUsedText(c) {
                    Text(used).font(.note).foregroundStyle(c.idle ? Color.secondary : Color.orange).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text(formatBytes(Int64(c.app.memory))).font(.figure)
        }
        .frame(minHeight: 34)   // the same with and without a second line
        .rowCard(chosen: chosen.contains(c.id))
        .contentShape(Rectangle())
        .onTapGesture { toggle(c) }
    }

    private func update(_ apps: [AppUsage]) {
        // While you work in another app, that app is left out; the list waits until you're back.
        guard !quitting, !loaded || NSApp.isActive else { return }
        let new = boostCandidates(apps)
        if loaded {
            // One you've used since is no longer a good guess.
            let used = candidates.filter(\.idle).map(\.id).filter { id in new.contains { $0.id == id && !$0.idle } }
            candidates = inSameOrder(new, as: candidates)
            chosen.subtract(used)
            chosen.formIntersection(candidates.map(\.id))
        } else {
            candidates = new
            chosen = Set(new.filter(\.idle).map(\.id))
            loaded = true
        }
    }

    private func toggle(_ c: BoostCandidate) {
        if chosen.contains(c.id) { chosen.remove(c.id) } else { chosen.insert(c.id) }
    }

    /// Not used since MacDoc opened, but that wasn't long enough ago to mean anything.
    private func tooSoon(_ c: BoostCandidate) -> Bool { c.lastUsed == nil && !c.idle && !c.isDocker }

    private func lastUsedText(_ c: BoostCandidate) -> String? {
        if c.isDocker { return "Stops your running containers" }
        if tooSoon(c) { return nil }
        guard let last = c.lastUsed else {
            return "Not used since MacDoc started \(AppUseTracker.shared.since.formatted(.relative(presentation: .named)))"
        }
        return c.idle ? "Last used \(last.formatted(.relative(presentation: .named)))" : "In use recently"
    }

    private func quitChosen() {
        let picked = candidates.filter { chosen.contains($0.id) }
        quitting = true
        result = nil
        picked.forEach { monitor.quit($0.app) }
        Task {
            // Give apps a moment to close (longer if one is slow), then see which are gone.
            var open = picked
            for second in 0..<45 {
                // Docker shuts its containers down first, which takes longer.
                if second >= 8, !open.contains(where: \.isDocker) { break }
                try? await Task.sleep(for: .seconds(1))
                let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
                open = picked.filter { running.contains($0.id) }
                if open.isEmpty { break }
            }
            let gone = picked.filter { c in !open.contains { $0.id == c.id } }
            closed += gone.map(\.app)
            candidates.removeAll { c in gone.contains { $0.id == c.id } }
            chosen = []
            quitting = false
            withAnimation { result = (gone.reduce(0) { $0 + $1.app.memory }, open.map(\.app.name)) }
            monitor.refresh()
        }
    }
}
