// The Memory & Processor tab: a plain-language version of Activity Monitor.

import AppKit
import SwiftUI

struct ProcessesView: View {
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
        default: return ("Processor is flat out", .red)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                summary
                boostBanner
                appList
                Text("Memory is what Activity Monitor calls “Memory”; Processor is the share of your whole processor over the last 2 seconds. A few macOS system processes run as another user and can't be read without an administrator password, so they aren't listed.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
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
                .font(.system(size: 26)).foregroundStyle(tight ? .orange : .purple)
                .symbolEffect(.pulse, isActive: tight)
            VStack(alignment: .leading, spacing: 3) {
                Text(tight ? "Memory is tight. Free some up?" : "Free up memory").font(.headline)
                Text(idle.isEmpty
                     ? "Quit apps you aren't using to give their memory back. You choose which."
                     : "\(idle.count) app\(idle.count == 1 ? "" : "s") you haven't used for a while hold about \(formatBytes(Int64(idleBytes))).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { showBoost = true } label: { Label("Free up memory", systemImage: "wand.and.sparkles") }
                .buttonStyle(.borderedProminent).tint(tight ? .orange : .purple)
                .controlSize(.large)
                .disabled(candidates.isEmpty)
        }
        .panel(highlight: tight ? .orange : nil)
    }

    // MARK: Summary

    var summary: some View {
        HStack(spacing: 16) {
            gauge(value: memoryUsed, tint: pressure.color, big: formatBytes(Int64(monitor.memory.used)),
                  small: "of \(formatBytes(Int64(monitor.memory.total))) memory", title: pressure.label, text: pressure.advice)
            gauge(value: monitor.cpuBusy / 100, tint: cpuLabel.1, big: "\(Int(monitor.cpuBusy.rounded()))%",
                  small: "of processor in use", title: cpuLabel.0,
                  text: monitor.cpuBusy < 40 ? "Plenty of power to spare." : "The apps at the top of the Processor list are doing the work.")
            VStack(alignment: .leading, spacing: 10) {
                Label("Swap", systemImage: "arrow.left.arrow.right.circle.fill").font(.headline)
                    .foregroundStyle(swapGB >= swapWarnGB ? .orange : .blue)
                Text(swapGB < 0.05 ? "None right now" : String(format: "%.1f GB", swapGB)).font(.system(size: 30, weight: .bold, design: .rounded))
                    .contentTransition(.numericText(value: swapGB))
                Text("Memory moved onto your disk when apps need more than your Mac has. It's what filled your disk before. Restarting clears it.")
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
                Text("\(Int((value * 100).rounded()))%").font(.system(.headline, design: .rounded))
                    .contentTransition(.numericText(value: value))
            }
            .frame(width: 84, height: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(tint)
                Text(big).font(.system(size: 24, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Text(small).font(.caption).foregroundStyle(.secondary)
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }

    // MARK: App list

    var appList: some View {
        let list = monitor.sorted
        let shown = showAll ? list : Array(list.prefix(12))
        let maxCPU = max(list.map(\.cpu).max() ?? 1, 5)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apps using your Mac").font(.title3.bold())
                    Text("Each app's helper processes are added up, so one app is one row.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !monitor.started { ProgressView().controlSize(.small) }
                Picker("Sort by", selection: $monitor.sort.animation(.spring(duration: 0.5))) {
                    ForEach(ProcessMonitor.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .labelsHidden()
            }

            VStack(spacing: 6) {
                ForEach(shown) { app in
                    AppRow(app: app, totalMemory: monitor.memory.total, maxCPU: maxCPU, highlight: monitor.sort) {
                        confirmQuit(app)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.spring(duration: 0.6), value: shown.map(\.id))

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

struct AppRow: View {
    let app: AppUsage
    let totalMemory: UInt64
    let maxCPU: Double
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

            meter(title: "Memory", value: formatBytes(Int64(app.memory)),
                  fraction: Double(app.memory) / Double(max(totalMemory, 1)) * 2.5, tint: memoryColor, bold: highlight == .memory)
            meter(title: "Processor", value: String(format: "%.1f%%", app.cpu),
                  fraction: app.cpu / maxCPU, tint: cpuColor, bold: highlight == .cpu)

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
        let count = "\(app.pids.count) process\(app.pids.count == 1 ? "" : "es")"
        return app.subtitle.isEmpty ? count : "\(count) · \(app.subtitle)"
    }

    func meter(title: String, value: String, fraction: Double, tint: Color, bold: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(bold ? .subheadline.bold() : .subheadline).monospacedDigit()
                    .contentTransition(.numericText())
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

    enum Phase: Equatable { case choose, quitting, done(freed: UInt64, stillOpen: [String]) }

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
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            case .done(let freed, let stillOpen): result(freed: freed, stillOpen: stillOpen)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(backdrop)
        .animation(.spring(duration: 0.5), value: phase)
        .onAppear {
            candidates = boostCandidates(monitor.apps)
            chosen = Set(candidates.filter(\.idle).map(\.id))
        }
    }

    var chooser: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Free up memory", systemImage: "wand.and.sparkles").font(.title2.bold())
            Text("Quitting an app gives all its memory back. Apps you haven't used for 30 minutes are ticked. Each app quits normally, so it can ask you to save first. Clearing memory without quitting apps (what “memory cleaners” do) only slows a Mac down, so Disk Helper doesn't do that.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(candidates) { c in
                        Toggle(isOn: Binding(get: { chosen.contains(c.id) },
                                             set: { on in if on { chosen.insert(c.id) } else { chosen.remove(c.id) } })) {
                            HStack(spacing: 12) {
                                Image(nsImage: c.app.icon).resizable().frame(width: 30, height: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.app.name).font(.headline)
                                    Text(lastUsedText(c)).font(.caption).foregroundStyle(c.idle ? Color.secondary : Color.orange)
                                }
                                Spacer()
                                Text(formatBytes(Int64(c.app.memory))).font(.subheadline.bold()).monospacedDigit()
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .background(.white.opacity(chosen.contains(c.id) ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .frame(maxHeight: 340)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button { quitChosen() } label: {
                    Text(chosen.isEmpty ? "Choose apps to quit"
                         : "Quit \(chosen.count) app\(chosen.count == 1 ? "" : "s") · frees about \(formatBytes(Int64(chosenBytes)))")
                }
                .buttonStyle(.borderedProminent).tint(.purple).controlSize(.large)
                .disabled(chosen.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    func result(freed: UInt64, stillOpen: [String]) -> some View {
        VStack(spacing: 12) {
            Image(systemName: freed > 0 ? "checkmark.circle.fill" : "hourglass")
                .font(.system(size: 48)).foregroundStyle(freed > 0 ? .green : .orange)
                .symbolEffect(.bounce, value: freed)
            Text(freed > 0 ? "Freed about \(formatBytes(Int64(freed)))" : "Nothing freed yet").font(.title2.bold())
            if !stillOpen.isEmpty {
                Text("Still open: \(stillOpen.joined(separator: ", ")). Check whether \(stillOpen.count == 1 ? "it is" : "they are") asking to save something.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("macOS will put spare memory to use again to keep things fast; that's normal.")
                .font(.caption2).foregroundStyle(.tertiary)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    func lastUsedText(_ c: BoostCandidate) -> String {
        guard let last = c.lastUsed else {
            return "Not used since Disk Helper started \(AppUseTracker.shared.since.formatted(.relative(presentation: .named)))"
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
            for _ in 0..<8 {
                try? await Task.sleep(for: .seconds(1))
                let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
                open = picked.filter { running.contains($0.id) }
                if open.isEmpty { break }
            }
            let freed = picked.filter { c in !open.contains { $0.id == c.id } }.reduce(UInt64(0)) { $0 + $1.app.memory }
            monitor.refresh()
            phase = .done(freed: freed, stillOpen: open.map(\.app.name))
        }
    }
}
