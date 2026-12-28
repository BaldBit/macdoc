// The live tiles at the top of the Clean Up tab: disk, processor, memory, swap,
// time since restart and what can be freed. Hover a tile to see what clicking does.

import SwiftUI

/// A tile that lights up under the pointer and, if it has an action, says what a click does.
struct DashTile<Extra: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    let value: String
    let detail: String
    var actionLabel: String?
    var action: (() -> Void)?
    @ViewBuilder var extra: Extra
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                if action != nil {
                    Image(systemName: "arrow.up.right").font(.caption.bold())
                        .foregroundStyle(hovering ? tint : Color.secondary.opacity(0.4))
                }
            }
            Text(value).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).contentTransition(.numericText())
            extra
            Spacer(minLength: 0)
            Text(hovering && actionLabel != nil ? actionLabel! : detail)
                .font(.caption).foregroundStyle(hovering && actionLabel != nil ? tint : .secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .background(tint.opacity(hovering ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(hovering ? 0.6 : 0.15)))
        .scaleEffect(hovering && action != nil ? 1.025 : 1)
        .shadow(color: tint.opacity(hovering ? 0.35 : 0), radius: 12)
        .animation(.spring(duration: 0.3), value: hovering)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onHover { hovering = $0 }
        .onTapGesture { action?() }
    }
}

/// A small live graph; point at it to read the value at that moment.
struct Sparkline: View {
    let values: [Double]      // 0...1, oldest first, one every 2 seconds
    let tint: Color
    let label: (Double) -> String
    @State private var hoverIndex: Int?

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack(alignment: .topLeading) {
                if pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                    }
                    .fill(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                    Path { p in p.addLines(pts) }
                        .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if let i = hoverIndex, i < pts.count {
                    Rectangle().fill(tint.opacity(0.5)).frame(width: 1, height: geo.size.height).offset(x: pts[i].x)
                    Circle().fill(tint).frame(width: 7, height: 7).offset(x: pts[i].x - 3.5, y: pts[i].y - 3.5)
                    let ago = (values.count - 1 - i) * 2
                    Text("\(label(values[i])) · \(ago == 0 ? "now" : "\(ago) s ago")")
                        .font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: Capsule())
                        .offset(x: min(max(pts[i].x - 40, 0), geo.size.width - 90), y: -18)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p) where values.count > 1:
                    let step = geo.size.width / CGFloat(max(values.count - 1, 1))
                    hoverIndex = min(max(Int((p.x / step).rounded()), 0), values.count - 1)
                default: hoverIndex = nil
                }
            }
        }
        .frame(height: 34)
    }

    func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let step = size.width / CGFloat(values.count - 1)
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(min(max(v, 0), 1)) * (size.height - 2) - 1)
        }
    }
}

/// The six tiles. Opening the window starts the process monitor for the live numbers.
struct Dashboard: View {
    @ObservedObject var model: Model
    @ObservedObject var monitor: ProcessMonitor
    @Binding var tab: Tab

    /// Apps worth naming: not macOS itself, and not MacDoc.
    var userApps: [AppUsage] { monitor.apps.filter { !$0.isSystem && $0.id != Bundle.main.bundlePath } }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            disk
            processor
            memory
            swap
            uptime
            canFree
        }
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    var disk: some View {
        DashTile(title: "Disk", symbol: "internaldrive.fill", tint: model.healthColor,
                 value: "\(Int((model.used * 100).rounded()))% used",
                 detail: "\(gbText(model.total - model.free)) of \(gbText(model.total)) GB. \(gbText(model.free)) GB free.",
                 actionLabel: "See what's using space", action: { go(.space) }) {
            GlowBar(value: model.used, tint: model.healthColor, height: 6)
        }
    }

    var processor: some View {
        let busiest = userApps.max { $0.cpu < $1.cpu }
        let tint: Color = monitor.cpuBusy > 80 ? .red : monitor.cpuBusy > 40 ? .orange : .green
        return DashTile(title: "Processor", symbol: "cpu", tint: tint,
                        value: "\(Int(monitor.cpuBusy.rounded()))%",
                        detail: busiest.map { $0.cpu >= 1 ? "Busiest: \($0.name) (\(String(format: "%.0f", $0.cpu))%)" : "Mostly idle" } ?? "Measuring…",
                        actionLabel: "See which apps use it", action: { go(.memory, sort: .cpu) }) {
            Sparkline(values: monitor.cpuHistory, tint: tint) { "\(Int(($0 * 100).rounded()))%" }
        }
    }

    var memory: some View {
        let mem = monitor.memory
        let biggest = userApps.max { $0.memory < $1.memory }
        let tint: Color = mem.pressure >= 4 ? .red : mem.pressure >= 2 ? .orange : .green
        let pressure = mem.pressure >= 4 ? "Overloaded" : mem.pressure >= 2 ? "Tight" : "Fine"
        return DashTile(title: "Memory · \(pressure)", symbol: "memorychip", tint: tint,
                        value: String(format: "%.1f of %.0f GB", Double(mem.used) / 1_073_741_824, Double(mem.total) / 1_073_741_824),
                        detail: biggest.map { "Most: \($0.name) (\(formatBytes(Int64($0.memory))))" } ?? "Measuring…",
                        actionLabel: mem.pressure >= 2 ? "Free up memory" : "See which apps use it",
                        action: { go(.memory, sort: .memory) }) {
            Sparkline(values: monitor.memoryHistory, tint: tint) { "\(Int(($0 * 100).rounded()))%" }
        }
    }

    var swap: some View {
        let high = model.swapGB >= swapWarnGB
        return DashTile(title: "Swap", symbol: "arrow.left.arrow.right.circle.fill", tint: high ? .orange : .blue,
                        value: model.swapGB < 0.05 ? "None" : String(format: "%.1f GB", model.swapGB),
                        detail: model.swapGB < 0.05 ? "Nothing has spilled from memory onto the disk."
                            : high ? "A lot of memory spilled onto the disk. A restart clears it." : "Some memory spilled onto the disk.",
                        actionLabel: "See what's using memory", action: { go(.memory, sort: .memory) }) {
            EmptyView()
        }
    }

    var uptime: some View {
        let days = Int(model.uptimeDays)
        let long = model.uptimeDays >= uptimeWarnDays
        return DashTile(title: "Since restart", symbol: "clock.fill", tint: long ? .orange : .purple,
                        value: days == 0 ? "Today" : "\(days) day\(days == 1 ? "" : "s")",
                        detail: long ? "Restarting soon would clear swap and apps that leak memory." : "Restarted recently. Nothing to do.") {
            EmptyView()
        }
    }

    var canFree: some View {
        DashTile(title: "Can free", symbol: "sparkles", tint: .mint,
                 value: model.scanning ? "Measuring…" : "\(gbText(model.cleanable)) GB",
                 detail: "Caches and leftovers that come back by themselves.",
                 actionLabel: model.cleanable > 0 ? "Review and clean" : nil,
                 action: model.cleanable > 0 ? { model.selectSafe(); model.showConfirm = true } : nil) {
            EmptyView()
        }
    }

    func go(_ target: Tab, sort: ProcessMonitor.Sort? = nil) {
        if let sort { monitor.sort = sort }
        withAnimation(.spring(duration: 0.45)) { tab = target }
    }
}
