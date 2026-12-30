// The Memory & Processor tab: a plain-language version of Activity Monitor.

import AppKit
import SwiftUI

struct ProcessesView: View {
    @Environment(\.palette) private var palette
    @ObservedObject var monitor: ProcessMonitor
    let swapGB: Double
    @State private var showAll = false
    @State private var showBoost = false

    var memoryUsed: Double { Double(monitor.memory.used) / Double(max(monitor.memory.total, 1)) }

    var pressure: (label: String, color: Color, advice: String) {
        switch monitor.memory.pressure {
        case 4: return ("Memory is overloaded", .red, "Your Mac is slowing down and swapping to disk. Quit one of the big apps below.")
        case 2: return ("Memory is tight", .orange, "macOS is squeezing memory hard. Quitting an app you aren't using will help.")
        default: return ("Memory is fine", .green, "There's room for what you're running. macOS keeps memory full on purpose to stay fast.")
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                summary
                boostBanner
                appList
                tipsSection
                Text("Memory is what Activity Monitor calls “Memory”; Processor is the share of your whole processor over the last 2 seconds. Some macOS processes run as another user and can't be read without an administrator password: their processor use is one row, and their memory isn't listed.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }.themedScroll()
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
        .sheet(isPresented: $showBoost) { BoostSheet(monitor: monitor) }
    }

    /// The one-click way to free memory; stands out when memory is tight.
    var boostBanner: some View {
        let tight = monitor.memory.pressure >= 2
        let candidates = boostCandidates(monitor.apps)
        let idle = candidates.filter(\.idle)
        let idleBytes = idle.reduce(UInt64(0)) { $0 + $1.app.memory }
        return HStack(spacing: 14) {
            Image(systemName: "wand.and.sparkles")
                .font(.system(size: 26)).foregroundStyle(tight ? .orange : palette.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(tight ? "Memory is tight. Free some up?" : "Free up memory").font(.headline)
                Text(idle.isEmpty
                     ? "Quit apps you aren't using to give their memory back. You choose which."
                     : "\(idle.count) app\(idle.count == 1 ? "" : "s") you haven't used for a while hold about \(formatBytes(Int64(idleBytes))).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { showBoost = true } label: { Label("Free up memory", systemImage: "wand.and.sparkles") }
                .buttonStyle(PrimaryButtonStyle(colors: tight ? [.orange, .red] : nil, large: true))
                .disabled(candidates.isEmpty)
        }
        .panel(highlight: tight ? .orange : nil)
    }

    @ViewBuilder var tipsSection: some View {
        let tips = memoryTips(monitor.apps)
        if !tips.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Make big apps use less").font(.title3.bold())
                    Text("macOS can't limit an app's memory, but these apps have settings that help.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                MemoryTipList(tips: tips)
            }
        }
    }

    // MARK: Summary

    var summary: some View {
        HStack(spacing: 16) {
            gauge(value: memoryUsed, tint: pressure.color, big: formatBytes(Int64(monitor.memory.used)),
                  small: "of \(formatBytes(Int64(monitor.memory.total))) memory", title: pressure.label, text: pressure.advice)
            gauge(value: monitor.cpuBusy / 100, tint: cpuLabel.1, big: "\(Int(monitor.cpuBusy.rounded()))%",
                  small: "of processor in use", title: cpuLabel.0,
                  text: monitor.cpuBusy < 40 ? "Plenty of power to spare." : busiestApps(monitor.apps, busy: monitor.cpuBusy))
            VStack(alignment: .leading, spacing: 10) {
                Label("Swap", systemImage: "arrow.left.arrow.right.circle.fill").font(.headline)
                    .foregroundStyle(swapGB >= swapWarnGB ? .orange : .blue)
                Text(swapGB < 0.05 ? "None right now" : String(format: "%.1f GB", swapGB)).font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Memory moved onto your disk when apps need more than your Mac has. Quitting big apps clears it, and so does restarting.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Compressed: \(formatBytes(Int64(monitor.memory.compressed)))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .panel()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func gauge(value: Double, tint: Color, big: String, small: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Ring(value: min(max(value, 0), 1), tint: tint, lineWidth: 11)
                RollingText(text: "\(Int((value * 100).rounded()))%", size: 15)
            }
            .frame(width: 84, height: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(tint)
                RollingText(text: big, size: 24, weight: .bold)
                Text(small).font(.caption).foregroundStyle(.secondary)
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
        let shown = showAll ? list : Array(list.prefix(12))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apps using your Mac").font(.title3.bold())
                    Text("Each app's helper processes are added up, so one app is one row.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !monitor.started { ProgressView().controlSize(.small) }
                SortMenu(selection: $monitor.sort.animation(.spring(duration: 0.5)), options: ProcessMonitor.Sort.options)
            }

            VStack(spacing: 6) {
                ForEach(shown) { app in
                    AppRow(app: app, totalMemory: monitor.memory.total, highlight: monitor.sort) {
                        confirmQuit(app)
                    }
                    .transition(.listRow)
                }
            }
            .rowsStayInside()

            if list.count > 12 {
                Button(showAll ? "Show fewer" : "Show all \(list.count)") { withAnimation(.spring) { showAll.toggle() } }
                    .buttonStyle(.borderless)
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
    @State private var hovering = false

    var memoryColor: Color {
        let share = Double(app.memory) / Double(max(totalMemory, 1))
        return share > 0.2 ? .red : share > 0.08 ? .orange : .blue
    }

    var cpuColor: Color { app.cpu > 50 ? .red : app.cpu > 15 ? .orange : .green }

    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: app.icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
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
                    Text("macOS").font(.caption).foregroundStyle(.tertiary)
                } else {
                    Button("Quit", action: onQuit).opacity(hovering ? 1 : 0.6)
                }
            }
            .frame(width: 56)
        }
        .padding(.vertical, 10).padding(.horizontal, 14)
        .background(.white.opacity(hovering ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
    }

    var subtitle: String {
        if app.isUnlisted { return app.subtitle }
        let count = "\(app.pids.count) process\(app.pids.count == 1 ? "" : "es")"
        return app.subtitle.isEmpty ? count : "\(count) · \(app.subtitle)"
    }

    func meter(title: String, value: String, fraction: Double, tint: Color, bold: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                RollingText(text: value, size: 12, weight: bold ? .bold : .regular)
            }
            GlowBar(value: min(fraction, 1), tint: tint, height: 5)
        }
        .frame(width: 170)
    }
}

// MARK: - Free up memory

/// Lists apps you can quit to free memory, the ones you've left alone ticked,
/// quits the ones you choose (each can still ask to save) and shows what came back.
struct BoostSheet: View {
    @ObservedObject var monitor: ProcessMonitor
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [BoostCandidate] = []
    @State private var chosen: Set<String> = []
    @State private var phase = Phase.choose
    @State private var loaded = false

    enum Phase: Equatable { case choose, quitting, done(freed: UInt64, stillOpen: [String], quit: [String]) }

    var chosenBytes: UInt64 { candidates.filter { chosen.contains($0.id) }.reduce(0) { $0 + $1.app.memory } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch phase {
            case .choose: chooser
            case .quitting:
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Asking \(chosen.count) app\(chosen.count == 1 ? "" : "s") to quit…").font(.headline)
                    Text("If one asks to save your work, answer it and it will finish quitting.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            case .done(let freed, let stillOpen, let quit): result(freed: freed, stillOpen: stillOpen, tips: memoryTips(candidates.map(\.app).filter { quit.contains($0.id) }))
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Backdrop())
        .animation(.spring(duration: 0.5), value: phase)
        .onAppear {
            // Opened from another tab, the last readings can be old: wait for fresh ones.
            if monitor.isRunning, monitor.started { load(monitor.apps) }
            monitor.start()
        }
        .onReceive(monitor.$apps.dropFirst()) { if !loaded { load($0) } }
        .onDisappear { monitor.stop() }
    }

    func load(_ apps: [AppUsage]) {
        candidates = boostCandidates(apps)
        chosen = Set(candidates.filter(\.idle).map(\.id))
        loaded = true
    }

    var chooser: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Free up memory", systemImage: "wand.and.sparkles").font(.title2.bold())
            Text("Quitting an app gives all its memory back. Apps you haven't used for 30 minutes are ticked. Each app quits normally, so it can ask you to save first. Clearing memory without quitting apps (what “memory cleaners” do) only slows a Mac down, so MacDoc doesn't do that.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if candidates.isEmpty {
                Text("No open app is using much memory.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            }
            if candidates.contains(where: tooSoon) {
                Label("MacDoc opened \(AppUseTracker.shared.since.formatted(.relative(presentation: .named))), so it can't tell yet which apps you've left alone. Tick the ones you don't need.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(candidates) { c in
                        // The label is drawn beside the box, not in it: a checkbox lines up with
                        // its label's first line of text, too high for a row with an icon.
                        HStack(spacing: 12) {
                            Toggle("\(c.app.name), \(formatBytes(Int64(c.app.memory)))",
                                   isOn: Binding(get: { chosen.contains(c.id) }, set: { _ in toggle(c) }))
                                .toggleStyle(.checkbox).labelsHidden()
                            Image(nsImage: c.app.icon).resizable().frame(width: 30, height: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.app.name).font(.headline)
                                if let used = lastUsedText(c) {
                                    Text(used).font(.callout).foregroundStyle(c.idle ? Color.secondary : Color.orange)
                                }
                            }
                            Spacer()
                            Text(formatBytes(Int64(c.app.memory))).font(.subheadline.bold()).monospacedDigit()
                        }
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .background(.white.opacity(chosen.contains(c.id) ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                        .onTapGesture { toggle(c) }
                    }
                }
            }.themedScroll()
            .frame(maxHeight: 340)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button { quitChosen() } label: {
                    Text(chosen.isEmpty ? "Choose apps to quit"
                         : "Quit \(chosen.count) app\(chosen.count == 1 ? "" : "s") · frees about \(formatBytes(Int64(chosenBytes)))")
                }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .disabled(chosen.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    func result(freed: UInt64, stillOpen: [String], tips: [MemoryTip]) -> some View {
        VStack(spacing: 12) {
            Image(systemName: freed > 0 ? "checkmark.circle.fill" : "hourglass")
                .font(.system(size: 48)).foregroundStyle(freed > 0 ? .green : .orange)
                .symbolEffect(.bounce, value: freed)
            Text(freed > 0 ? "Freed about \(formatBytes(Int64(freed)))" : "Nothing freed yet").font(.title2.bold())
            if !stillOpen.isEmpty {
                Text("Still open: \(stillOpen.joined(separator: ", ")). Check whether \(stillOpen.count == 1 ? "it is" : "they are") asking to save something.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("macOS will put spare memory to use again to keep things fast; that's normal.")
                .font(.subheadline).foregroundStyle(.tertiary)
            if !tips.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("To use less when you open \(tips.count == 1 ? "it" : "them") again").font(.headline)
                    ScrollView { MemoryTipList(tips: tips) }.themedScroll().frame(maxHeight: 260)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    func toggle(_ c: BoostCandidate) {
        if chosen.contains(c.id) { chosen.remove(c.id) } else { chosen.insert(c.id) }
    }

    /// Not used since MacDoc opened, but that wasn't long enough ago to mean anything.
    func tooSoon(_ c: BoostCandidate) -> Bool { c.lastUsed == nil && !c.idle && !c.isDocker }

    func lastUsedText(_ c: BoostCandidate) -> String? {
        if c.isDocker { return "Stops your running containers" }
        if tooSoon(c) { return nil }
        guard let last = c.lastUsed else {
            return "Not used since MacDoc started \(AppUseTracker.shared.since.formatted(.relative(presentation: .named)))"
        }
        return c.idle ? "Last used \(last.formatted(.relative(presentation: .named)))" : "In use recently"
    }

    func quitChosen() {
        let picked = candidates.filter { chosen.contains($0.id) }
        phase = .quitting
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
            let closed = picked.filter { c in !open.contains { $0.id == c.id } }
            let freed = closed.reduce(UInt64(0)) { $0 + $1.app.memory }
            monitor.refresh()
            phase = .done(freed: freed, stillOpen: open.map(\.app.name), quit: closed.map(\.id))
        }
    }
}
