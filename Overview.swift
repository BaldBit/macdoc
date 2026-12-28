// The Overview tab: a calm, live picture of the whole Mac. Neutral cards, with
// colour kept for the data itself; orange and red only when something needs you.

import Charts
import SwiftUI

private let cpuTint = Color(red: 0.35, green: 0.72, blue: 1.0)
private let memTint = Color(red: 0.68, green: 0.50, blue: 1.0)
private let downTint = Color(red: 0.30, green: 0.85, blue: 0.65)
private let upTint = Color(red: 1.0, green: 0.62, blue: 0.35)
private let gib = 1_073_741_824.0

// MARK: - Building blocks

/// A dark glass card with a small heading.
struct Card<Content: View, Accessory: View>: View {
    let title: String
    let symbol: String
    var index = 0
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @State private var shown = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.caption.weight(.semibold))
                Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).lineLimit(1).fixedSize()
                Spacer()
                accessory
            }
            .foregroundStyle(.secondary)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(hovering ? 0.055 : 0.035), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(hovering ? 0.14 : 0.07)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: hovering)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 14)
        .onAppear { withAnimation(.spring(duration: 0.7).delay(Double(index) * 0.06)) { shown = true } }
    }
}

extension Card where Accessory == EmptyView {
    init(title: String, symbol: String, index: Int = 0, @ViewBuilder content: () -> Content) {
        self.init(title: title, symbol: symbol, index: index, accessory: { EmptyView() }, content: content)
    }
}

/// A big number with a smaller unit, e.g. "23" "%".
struct BigValue: View {
    let value: String
    var unit = ""
    var size: CGFloat = 34

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
            if !unit.isEmpty { Text(unit).font(.system(size: size * 0.42, weight: .medium, design: .rounded)).foregroundStyle(.secondary) }
        }
    }
}

struct Pill: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// A pulsing dot that says the numbers are live.
struct LiveDot: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(.green.opacity(0.35)).frame(width: 14, height: 14).scaleEffect(pulse ? 1.4 : 0.6).opacity(pulse ? 0 : 1)
            Circle().fill(.green).frame(width: 7, height: 7)
        }
        .onAppear { withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true } }
    }
}

/// A smooth live chart of the last two minutes; point at it to read a moment.
struct LiveChart: View {
    let series: [(name: String, samples: [Sample], tint: Color, filled: Bool)]
    let maxValue: Double?
    let format: (Double) -> String
    @State private var selected: Date?

    var body: some View {
        let end = series.first?.samples.last?.date ?? Date()
        Chart {
            ForEach(series, id: \.name) { s in
                ForEach(s.samples) { sample in
                    if s.filled {
                        AreaMark(x: .value("Time", sample.date), y: .value(s.name, sample.value), series: .value("Series", s.name))
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(LinearGradient(colors: [s.tint.opacity(0.35), s.tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    }
                    LineMark(x: .value("Time", sample.date), y: .value(s.name, sample.value), series: .value("Series", s.name))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(s.tint)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                }
            }
            if let selected, let readings = reading(at: selected) {
                RuleMark(x: .value("Time", readings.date))
                    .foregroundStyle(.white.opacity(0.25))
                    .annotation(position: .top, alignment: .center, spacing: 4, overflowResolution: .init(x: .fit, y: .disabled)) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(readings.values, id: \.name) { v in
                                HStack(spacing: 4) {
                                    Circle().fill(v.tint).frame(width: 6, height: 6)
                                    Text(format(v.value)).font(.caption2.bold()).monospacedDigit()
                                }
                            }
                            Text(ago(readings.date, end)).font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                    }
            }
        }
        .chartXScale(domain: end.addingTimeInterval(-SystemMonitor.window)...end)
        .chartYScale(domain: 0...(maxValue ?? max(series.flatMap { $0.samples.map(\.value) }.max() ?? 1, 1) * 1.15))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 4])).foregroundStyle(.white.opacity(0.12))
                AxisValueLabel { if let v = value.as(Double.self) { Text(format(v)).font(.caption2).foregroundStyle(.tertiary) } }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { _ in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): selected = proxy.value(atX: point.x, as: Date.self)
                        case .ended: selected = nil
                        }
                    }
            }
        }
    }

    func reading(at date: Date) -> (date: Date, values: [(name: String, value: Double, tint: Color)])? {
        guard let first = series.first, let nearest = first.samples.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) })
        else { return nil }
        let values = series.compactMap { s in
            s.samples.first { $0.date == nearest.date }.map { (name: s.name, value: $0.value, tint: s.tint) }
        }
        return (nearest.date, values)
    }

    func ago(_ date: Date, _ end: Date) -> String {
        let s = Int(end.timeIntervalSince(date).rounded())
        return s < 2 ? "now" : "\(s) s ago"
    }
}

// MARK: - Overview

struct OverviewView: View {
    @ObservedObject var sys: SystemMonitor
    @ObservedObject var monitor: ProcessMonitor
    @ObservedObject var model: Model
    @Binding var tab: Tab
    @State private var topBy: ProcessMonitor.Sort = .cpu
    @ObservedObject private var bt = BluetoothMonitor.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                HStack(spacing: 14) {
                    processorCard.frame(maxWidth: .infinity)
                    memoryCard.frame(width: 300)
                }
                .frame(height: 290)
                HStack(spacing: 14) {
                    networkCard
                    storageCard
                    if !model.vpns.isEmpty { vpnCard }
                }
                .frame(height: 220)
                HStack(spacing: 14) {
                    batteryCard.frame(maxWidth: .infinity)
                    topAppsCard.frame(maxWidth: .infinity)
                    checkupCard.frame(width: 260)
                }
                .frame(height: 300)
            }
            .padding(24)
        }
        .onAppear { sys.start(); monitor.start() }
        .onDisappear { sys.stop(); monitor.stop() }
    }

    // MARK: Header

    var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(sys.computerName).font(.system(size: 26, weight: .bold, design: .rounded))
                    LiveDot()
                }
                Text([sys.chip, sys.macOS, String(format: "%.0f GB memory", Double(sys.memory.total) / gib), uptimeText]
                    .filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                if let vpn = model.vpnConnected {
                    Pill(text: vpn ? "VPN on" : "VPN off", symbol: vpn ? "checkmark.shield.fill" : "shield.slash", tint: vpn ? .green : .gray)
                }
                Pill(text: thermalText.0, symbol: "thermometer.medium", tint: thermalText.1)
            }
        }
        .padding(.horizontal, 4)
    }

    var uptimeText: String {
        let hours = model.uptimeDays * 24
        return hours < 1 ? "up just now" : hours < 48 ? "up \(Int(hours)) h" : "up \(Int(model.uptimeDays)) days"
    }

    var thermalText: (String, Color) {
        switch sys.thermal {
        case .nominal: ("Cool", .green)
        case .fair: ("Warm", .yellow)
        case .serious: ("Hot, slowing down", .orange)
        case .critical: ("Very hot", .red)
        @unknown default: ("Normal", .green)
        }
    }

    // MARK: Processor

    var processorCard: some View {
        Card(title: "Processor", symbol: "cpu", index: 0, accessory: {
            Text("\(sys.cores.count) cores").font(.caption)
        }) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    BigValue(value: "\(Int((sys.cpu * 100).rounded()))", unit: "%")
                    LiveChart(series: [("Processor", sys.cpuHistory, cpuTint, true)], maxValue: 1) { "\(Int(($0 * 100).rounded()))%" }
                }
                coreBars.frame(width: 150)
            }
        }
    }

    var coreBars: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Each core").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Array(sys.cores.enumerated()), id: \.offset) { i, load in
                    VStack(spacing: 4) {
                        GeometryReader { geo in
                            ZStack(alignment: .bottom) {
                                Capsule().fill(.white.opacity(0.06))
                                Capsule()
                                    .fill(LinearGradient(colors: [cpuTint.opacity(0.55), load > 0.85 ? .orange : cpuTint], startPoint: .bottom, endPoint: .top))
                                    .frame(height: max(geo.size.height * load, 4))
                            }
                        }
                        Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: Memory

    var memoryCard: some View {
        let m = sys.memory
        let parts: [(String, UInt64, Color)] = [
            ("Apps", m.app, memTint), ("macOS (wired)", m.wired, Color(red: 0.95, green: 0.45, blue: 0.75)),
            ("Compressed", m.compressed, Color(red: 0.45, green: 0.55, blue: 1.0)), ("Cached files", m.cached, .white.opacity(0.28)),
            ("Free", m.free, .white.opacity(0.08)),
        ]
        let pressure: (String, Color) = m.pressure >= 4 ? ("Overloaded", .red) : m.pressure >= 2 ? ("Tight", .orange) : ("Fine", .green)
        return Card(title: "Memory", symbol: "memorychip", index: 1, accessory: {
            Text(pressure.0).font(.caption.weight(.semibold)).foregroundStyle(pressure.1)
        }) {
            HStack(spacing: 14) {
                ZStack {
                    Chart(parts, id: \.0) { part in
                        SectorMark(angle: .value("Size", Double(part.1)), innerRadius: .ratio(0.72), angularInset: 1.5)
                            .cornerRadius(3)
                            .foregroundStyle(part.2)
                    }
                    VStack(spacing: 0) {
                        Text(String(format: "%.1f", Double(m.used) / gib)).font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit().contentTransition(.numericText())
                        Text("of \(Int((Double(m.total) / gib).rounded())) GB").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 118, height: 118)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(parts, id: \.0) { part in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(part.2).frame(width: 8, height: 8)
                            Text(part.0).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(String(format: "%.1f", Double(part.1) / gib)).font(.caption.weight(.semibold)).monospacedDigit()
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            LiveChart(series: [("Memory", sys.memoryHistory, memTint, true)], maxValue: 1) { "\(Int(($0 * 100).rounded()))%" }
                .frame(height: 64)
        }
    }

    // MARK: Network, storage, battery

    var networkCard: some View {
        Card(title: "Network", symbol: "network", index: 2) {
            HStack(spacing: 18) {
                speed("Download", sys.down, "arrow.down", downTint)
                speed("Upload", sys.up, "arrow.up", upTint)
            }
            LiveChart(series: [("Download", sys.downHistory, downTint, true), ("Upload", sys.upHistory, upTint, false)],
                      maxValue: nil, format: formatSpeed)
        }
    }

    func speed(_ title: String, _ value: Double, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(tint)
            Text(formatSpeed(value)).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
        }
    }

    var storageCard: some View {
        let tint = model.healthColor
        return Card(title: "Storage", symbol: "internaldrive", index: 3) {
            HStack(spacing: 16) {
                ZStack {
                    Ring(value: model.used, tint: tint, lineWidth: 9)
                    VStack(spacing: 0) {
                        Text("\(Int((model.used * 100).rounded()))%").font(.system(size: 18, weight: .semibold, design: .rounded))
                        Text("used").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 92, height: 92)
                VStack(alignment: .leading, spacing: 6) {
                    BigValue(value: gbText(model.free), unit: "GB free", size: 24)
                    Text("of \(gbText(model.total)) GB").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Label(formatSpeed(sys.read), systemImage: "arrow.down.doc").help("Reading from disk")
                        Label(formatSpeed(sys.write), systemImage: "arrow.up.doc").help("Writing to disk")
                    }
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(.spring(duration: 0.45)) { tab = .storage }
            } label: {
                Label(model.cleanable > 0 ? "Clean up \(formatBytes(model.cleanable))" : "Open Clean Up", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
    }

    var vpnCard: some View {
        let on = model.vpns.filter(\.isOn).count
        return Card(title: "VPN", symbol: "lock.shield", index: 4, accessory: {
            Text(on > 0 ? "\(on) connected" : "Not connected").font(.caption.weight(.semibold))
                .foregroundStyle(on > 0 ? .green : .secondary)
        }) {
            ScrollView { VPNBlock(model: model, showTitle: false) }
        }
    }

    var batteryCard: some View {
        Card(title: "Batteries", symbol: "battery.75percent", index: 5, accessory: {
            Text("\(bt.devices.count) device\(bt.devices.count == 1 ? "" : "s")").font(.caption)
        }) {
            VStack(alignment: .leading, spacing: 12) {
                if let b = sys.battery {
                    macBattery(b)
                    Divider()
                }
                ScrollView { BTDeviceList(bt: bt, compact: true) }
            }
        }
    }

    func macBattery(_ b: BatteryInfo) -> some View {
        let tint: Color = b.percent <= 15 && !b.onPower ? .red : b.percent <= 30 && !b.onPower ? .orange : .green
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label("This Mac", systemImage: "laptopcomputer").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(b.charging ? "Charging" : b.onPower ? "On power" : "On battery").font(.caption.weight(.semibold))
                    .foregroundStyle(b.charging || b.onPower ? .green : .secondary)
            }
            HStack(alignment: .bottom, spacing: 16) {
                BigValue(value: "\(b.percent)", unit: "%", size: 28)
                Spacer(minLength: 0)
                if let minutes = b.minutesLeft { fact(b.charging ? "Until full" : "Time left", "\(minutes / 60)h \(minutes % 60)m") }
                if let health = b.health { fact("Health", "\(health)%") }
                if let cycles = b.cycles { fact("Cycles", "\(cycles)") }
            }
            // The battery itself, filling to the charge level.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.07))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [tint.opacity(0.6), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(b.percent) / 100)
                        .overlay(alignment: .trailing) {
                            if b.charging { Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(.black.opacity(0.6)).padding(.trailing, 4) }
                        }
                }
            }
            .frame(height: 14)
        }
    }

    func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
        }
    }

    // MARK: Top apps

    var topAppsCard: some View {
        let apps = monitor.apps.filter { !$0.isSystem && $0.id != Bundle.main.bundlePath }
            .sorted { topBy == .cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
            .prefix(5)
        let top = max(apps.map { topBy == .cpu ? $0.cpu : Double($0.memory) }.max() ?? 1, topBy == .cpu ? 10 : 1)
        return Card(title: "Top apps", symbol: "square.stack.3d.up", index: 7, accessory: {
            Picker("", selection: $topBy.animation(.spring(duration: 0.5))) {
                Text("Processor").tag(ProcessMonitor.Sort.cpu)
                Text("Memory").tag(ProcessMonitor.Sort.memory)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 150)
        }) {
            VStack(spacing: 9) {
                ForEach(Array(apps)) { app in
                    let value = topBy == .cpu ? app.cpu : Double(app.memory)
                    HStack(spacing: 10) {
                        Image(nsImage: app.icon).resizable().aspectRatio(contentMode: .fit).frame(width: 24, height: 24)
                        VStack(spacing: 5) {
                        HStack {
                            Text(app.name).font(.callout).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 6)
                            Text(topBy == .cpu ? String(format: "%.1f%%", app.cpu) : formatBytes(Int64(app.memory)))
                                .font(.callout.weight(.semibold)).monospacedDigit()
                                .contentTransition(.numericText())
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.05))
                                Capsule().fill(LinearGradient(colors: [(topBy == .cpu ? cpuTint : memTint).opacity(0.5), topBy == .cpu ? cpuTint : memTint],
                                                              startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(geo.size.width * value / top, 4))
                            }
                        }
                        .frame(height: 5)
                        }
                    }
                    .transition(.opacity.combined(with: .offset(y: 24)))
                }
            }
            .animation(.spring(duration: 0.6), value: apps.map(\.id))
            Spacer(minLength: 0)
            Button {
                monitor.sort = topBy
                withAnimation(.spring(duration: 0.45)) { tab = .memory }
            } label: { Label("All apps", systemImage: "arrow.right") }
            .buttonStyle(.borderless).font(.caption)
        }
    }

    // MARK: Checkup

    /// A short health check, each line green, orange or red.
    var checkupCard: some View {
        let mem = sys.memory
        let checks: [(String, String, Color)] = [
            ("Disk space", model.free < warnBelow ? "Low: \(gbText(model.free)) GB free" : model.free < 30 * gb ? "Getting tight" : "Plenty free",
             model.free < warnBelow ? .red : model.free < 30 * gb ? .orange : .green),
            ("Memory", mem.pressure >= 4 ? "Overloaded" : mem.pressure >= 2 ? "Tight. Quit apps you don't use" : "Fine",
             mem.pressure >= 4 ? .red : mem.pressure >= 2 ? .orange : .green),
            ("Swap", model.swapGB < 0.05 ? "None" : String(format: "%.1f GB on disk", model.swapGB), model.swapGB >= swapWarnGB ? .orange : .green),
            ("Temperature", thermalText.0, thermalText.1),
            ("Restart", model.uptimeDays >= uptimeWarnDays ? "Due, \(Int(model.uptimeDays)) days up" : "Not needed",
             model.uptimeDays >= uptimeWarnDays ? .orange : .green),
        ]
        let good = checks.filter { $0.2 == .green }.count
        return Card(title: "Checkup", symbol: "stethoscope", index: 6, accessory: {
            Text("\(good) of \(checks.count) good").font(.caption.weight(.semibold)).foregroundStyle(good == checks.count ? .green : .orange)
        }) {
            VStack(alignment: .leading, spacing: 11) {
                ForEach(checks, id: \.0) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: c.2 == .green ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(c.2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.0).font(.callout.weight(.semibold))
                            Text(c.1).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
