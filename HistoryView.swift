// The History tab: the last day or week on a timeline, and what happened in plain words.

import AppKit
import SwiftUI

private let lanes: [(title: String, tint: Color)] = [
    ("Processor", Color(red: 0.35, green: 0.72, blue: 1.0)), ("Memory", Color(red: 0.68, green: 0.50, blue: 1.0)),
    ("Free space", Color(red: 0.30, green: 0.85, blue: 0.65)), ("Battery", Color(red: 1.0, green: 0.75, blue: 0.35)),
]

/// Heights 0...1 across the width, nil where nothing was recorded.
private struct Lane: Shape {
    let values: [Double?]
    let filled: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step = rect.width / CGFloat(max(values.count, 1))
        var run: [CGPoint] = []
        func finish() {
            guard let first = run.first, let last = run.last else { return }
            // One reading on its own still shows, as a short dash.
            let points = run.count == 1 ? [CGPoint(x: first.x - step / 2, y: first.y), CGPoint(x: first.x + step / 2, y: first.y)] : run
            path.addLines(points)
            if filled {
                path.addLine(to: CGPoint(x: max(last.x, points.last!.x), y: rect.maxY))
                path.addLine(to: CGPoint(x: points[0].x, y: rect.maxY))
                path.closeSubpath()
            }
            run = []
        }
        for (i, value) in values.enumerated() {
            if let value { run.append(CGPoint(x: (CGFloat(i) + 0.5) * step, y: rect.maxY - CGFloat(min(max(value, 0), 1)) * rect.height)) } else { finish() }
        }
        finish()
        return path
    }
}

struct HistoryView: View {
    enum Part { case events, apps }
    enum Span: String, CaseIterable {
        case hours = "6 hours", day = "24 hours", week = "7 days"
        var seconds: TimeInterval { switch self { case .hours: 6 * 3600; case .day: 86400; case .week: 7 * 86400 } }
    }
    @Environment(\.palette) private var palette
    @ObservedObject var recorder: Recorder
    @AppStorage(Recorder.setting) private var recording = true
    @State private var span = Span.day
    @State private var part = Part.events
    @State private var selected: HistoryEvent?
    @State private var hoverX: CGFloat?
    @State private var cells: [[Double?]] = []
    @State private var range: ClosedRange<Date> = Date.distantPast...Date()
    private let buckets = 240

    var shown: [Reading] { recorder.readings.filter { range.contains($0.date) } }
    var events: [HistoryEvent] { recorder.events.filter { $0.end >= range.lowerBound } }

    var body: some View {
        Page(scrolls: false) {
            SectionTitle(title: "What your Mac has been doing", detail: "One reading a minute, kept for 7 days on this Mac only.") {
                Picker("Show", selection: $span) { ForEach(Span.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            }
            if !recording { paused }
            if !recorder.loaded { ProgressView().frame(maxWidth: .infinity).padding(40) }
            else if recorder.readings.count < 2 { waiting }
            else {
                timeline
                TabPage(selection: $part, tabs: [
                    PageTab(value: .events, title: "What happened", symbol: "exclamationmark.bubble.fill", detail: events.isEmpty ? "" : "\(events.count)"),
                    PageTab(value: .apps, title: "Busiest apps", symbol: "list.number"),
                ]) {
                    switch part {
                    case .events: happened
                    case .apps: summary
                    }
                }
                .padding(.top, Gap.small)
            }
        }
        .onAppear { recorder.load() }
        .onDisappear { recorder.unload() }
        .onChange(of: span) { selected = nil; arrange() }
        .onChange(of: recorder.readings, initial: true) { arrange() }
    }

    var paused: some View {
        HStack {
            Label("Recording is off, so nothing new is added here.", systemImage: "pause.circle.fill")
            Spacer()
            Button("Turn on") { recording = true; recorder.update() }.buttonStyle(PrimaryButtonStyle())
        }
        .panel(highlight: .orange)
    }

    var waiting: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").font(.symbolLarge).foregroundStyle(palette.accent)
            Text("MacDoc has just started keeping history").font(.strong)
            Text("Come back in a few minutes for the first readings. Slowdowns, lost space and battery drains show up here as they happen, while MacDoc is running.")
                .font(.note).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30).panel()
    }

    // MARK: Timeline

    /// Averages the readings into as many steps as the chart has room for.
    func arrange() {
        let end = Date(), start = end.addingTimeInterval(-span.seconds)
        range = start...end
        let list = recorder.readings.filter { $0.date >= start }
        var groups = [[Reading]](repeating: [], count: buckets)
        for r in list { groups[min(max(Int(r.date.timeIntervalSince(start) / span.seconds * Double(buckets)), 0), buckets - 1)].append(r) }
        let low = Double(list.map(\.free).min() ?? 0), high = Double(list.map(\.free).max() ?? 1)
        // At least 10 GB from bottom to top, so small everyday changes stay small.
        let room = max(high - low, 10 * Double(gb)) * 1.2, floor = max((low + high) / 2 - room / 2, 0)
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        cells = [groups.map { mean($0.map { $0.cpu / 100 }) }, groups.map { mean($0.map(\.memory)) },
                 groups.map { mean($0.map { (Double($0.free) - floor) / room }) }, groups.map { mean($0.compactMap { $0.battery.map { Double($0) / 100 } }) }]
    }

    var timeline: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in readout(width: geo.size.width) }.frame(height: 34)
            VStack(spacing: 6) {
                ForEach(cells.indices.filter { i in cells[i].contains { $0 != nil } }, id: \.self) { i in
                    ZStack(alignment: .topLeading) {
                        Lane(values: cells[i], filled: true).fill(lanes[i].tint.opacity(0.16))
                        Lane(values: cells[i], filled: false).stroke(lanes[i].tint, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                        Text(lanes[i].title).font(.labelStrong).foregroundStyle(lanes[i].tint)
                            .padding(.horizontal, 4).background(.black.opacity(0.35), in: Capsule())
                    }
                    .frame(height: 46)
                    .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: Corner.small))
                    .accessibilityElement().accessibilityLabel("\(lanes[i].title) over the last \(span.rawValue)")
                }
            }
            .overlay { GeometryReader { geo in marks(geo.size) } }
            HStack {
                ForEach(0..<5) { i in
                    if i > 0 { Spacer() }
                    Text(label(range.lowerBound.addingTimeInterval(span.seconds * Double(i) / 4), last: i == 4)).font(.label).foregroundStyle(.secondary)
                }
            }
        }
        .panel()
    }

    func label(_ date: Date, last: Bool) -> String {
        last ? "Now" : span == .week ? date.formatted(.dateTime.weekday(.abbreviated).hour()) : date.formatted(date: .omitted, time: .shortened)
    }

    func x(_ date: Date, _ width: CGFloat) -> CGFloat { min(max(date.timeIntervalSince(range.lowerBound) / span.seconds, 0), 1) * width }

    /// Event bands and the pointer's line. Moving the pointer redraws only this, not the charts.
    func marks(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(events) { event in
                let from = x(event.start, size.width), to = x(event.end, size.width), on = selected == event
                Rectangle().fill(color(event.kind).opacity(on ? 0.35 : 0.13)).frame(width: max(to - from, 3), height: size.height).offset(x: from)
            }
            if let hoverX { Rectangle().fill(.white.opacity(0.5)).frame(width: 1, height: size.height).offset(x: hoverX) }
            Color.clear.contentShape(Rectangle())
                .onContinuousHover { if case .active(let p) = $0 { hoverX = min(max(p.x, 0), size.width) } else { hoverX = nil } }
                .onTapGesture { point in
                    selected = events.first { x($0.start, size.width) - 4 <= point.x && point.x <= x($0.end, size.width) + 4 }
                }
        }
    }

    /// The reading nearest the pointer, or the latest one.
    func readout(width: CGFloat) -> some View {
        let list = shown
        let target = hoverX.map { range.lowerBound.addingTimeInterval(Double($0 / max(width, 1)) * span.seconds) } ?? range.upperBound
        let near = list.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
        let reading = near.flatMap { hoverX == nil || abs($0.date.timeIntervalSince(target)) <= max(span.seconds / Double(buckets), 120) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 3) {
            if let r = reading {
                HStack(spacing: 14) {
                    Text(r.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())).fontWeight(.semibold)
                    Text("Processor \(Int(r.cpu.rounded()))%").foregroundStyle(lanes[0].tint)
                    Text("Memory \(Int((r.memory * 100).rounded()))%").foregroundStyle(lanes[1].tint)
                    Text("\(formatBytes(r.free)) free").foregroundStyle(lanes[2].tint)
                    if let b = r.battery { Text("Battery \(b)%").foregroundStyle(lanes[3].tint) }
                }
                .font(.note).monospacedDigit().lineLimit(1)
                Text("Busiest: " + r.apps.sorted { $0.c > $1.c }.prefix(3).map { "\($0.name) \(String(format: "%.0f%%", $0.c))" }.joined(separator: " · "))
                    .font(.note).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("No reading here").font(.note).foregroundStyle(.secondary)
                Text("The Mac was asleep or MacDoc wasn't running.").font(.note).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: What happened

    func color(_ kind: HistoryEvent.Kind) -> Color {
        switch kind { case .processor: .orange; case .memory: .red; case .space: .yellow; case .battery, .sleepBattery: .pink }
    }

    func symbol(_ kind: HistoryEvent.Kind) -> String {
        switch kind {
        case .processor: "cpu.fill"; case .memory: "memorychip.fill"; case .space: "internaldrive.fill"
        case .battery: "battery.25percent"; case .sleepBattery: "moon.zzz.fill"
        }
    }

    var happened: some View {
        Group {
            if events.isEmpty {
                Label("Nothing out of the ordinary: no slowdowns, sudden space loss or fast battery drain.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).frame(maxWidth: .infinity, alignment: .leading).panel()
            }
            Paged(items: events, size: 4, resetOn: span) { row($0) }
        }
    }

    func row(_ event: HistoryEvent) -> some View {
        let times = event.culprit == nil ? 1 : recorder.events.filter { $0.kind == event.kind && $0.culprit == event.culprit }.count
        return Button { selected = selected == event ? nil : event } label: {
            HStack(spacing: Gap.medium) {
                Image(systemName: symbol(event.kind)).font(.symbolMedium).foregroundStyle(color(event.kind)).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Gap.small) {
                        Text(event.title).font(.strong)
                        if times > 1 { Text("\(times) times in the last 7 days").font(.note).foregroundStyle(.orange) }
                    }
                    .lineLimit(1)
                    Text(event.detail).font(.note).foregroundStyle(.secondary).lineLimit(1).help(event.detail)
                }
                Spacer()
                Text(when(event)).font(.note).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            .rowCard(chosen: selected == event)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show it on the timeline")
    }

    func when(_ e: HistoryEvent) -> String {
        let minutes = max(Int(e.end.timeIntervalSince(e.start) / 60), 1)
        let length = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
        return "\(e.start.formatted(.dateTime.weekday(.wide).hour().minute()))\n\(length)"
    }

    // MARK: Summary

    var summary: some View {
        let list = shown
        // Each reading covers about a minute of the whole processor.
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let cpu = busiest(list) { $0.c / 100 * cores }
        let written = busiest(list) { Double($0.w) }
        return HStack(alignment: .top, spacing: Gap.cards) {
            ranking("Used the processor most", "cpu", cpu) { $0 < 60 ? "\(max(Int($0), 1)) core min" : String(format: "%.1f core hours", $0 / 60) }
            ranking("Wrote the most to disk", "internaldrive", written) { formatBytes(Int64($0)) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func ranking(_ title: String, _ symbol: String, _ list: [(key: String, total: Double)], _ text: @escaping (Double) -> String) -> some View {
        Card(title: title, symbol: symbol) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(list, id: \.key) { entry in
                    HStack(spacing: 10) {
                        Group {
                            if entry.key.hasPrefix("/") { Image(nsImage: NSWorkspace.shared.icon(forFile: entry.key)).resizable() }
                            else { Image(systemName: entry.key == "macOS" ? "apple.logo" : "terminal.fill").resizable().foregroundStyle(.secondary) }
                        }
                        .aspectRatio(contentMode: .fit).frame(width: 20, height: 20)
                        Text(AppShare(k: entry.key, c: 0, m: 0, w: 0).name).lineLimit(1)
                        Spacer()
                        Text(text(entry.total)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if list.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            }
        }
    }
}
