// Live numbers and VPN switches for the menu bar panel.

import AppKit
import SwiftUI

// MARK: - VPN

struct VPNService: Identifiable, Equatable {
    let id: String          // the service ID scutil uses
    let name: String
    let status: String      // Connected, Connecting, Disconnected, Disconnecting…
    let appID: String?      // the VPN app's bundle ID, for apps such as Azure VPN

    var isOn: Bool { status == "Connected" || status == "Connecting" }
    var busy: Bool { status == "Connecting" || status == "Disconnecting" }
}

/// The VPNs set up on this Mac (built-in ones and those added by VPN apps).
func listVPNs() -> [VPNService] {
    // * (Disconnected)   1AC2…F6 VPN (com.microsoft.AzureVpnMac) "vpn-general"   [VPN:com.microsoft.AzureVpnMac]
    let pattern = #"\((\w+)\)\s+([0-9A-Fa-f-]{36})\s+\S+\s+(?:\(([^)]+)\)\s+)?"(.*?)""#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    return sh("scutil --nc list").out.split(separator: "\n").compactMap { line in
        let text = String(line)
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: text).map { String(text[$0]) } }
        guard let status = group(1), let id = group(2), let name = group(4) else { return nil }
        let app = group(3).flatMap { $0.contains(".") ? $0 : nil }
        return VPNService(id: id, name: name, status: status, appID: app)
    }
}

// MARK: - Live numbers

@MainActor
final class SystemStats: ObservableObject {
    /// Started at launch: the menu bar item shows these all the time, the panel reuses them.
    static let shared = SystemStats()
    @Published var cpu = 0.0
    @Published var memory = MemorySummary()
    private var ticks = cpuTicks()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        // The processor's share is measured between two moments: straight away it would cover
        // almost no time and could say 100%, so its first reading comes after a second.
        memory = memorySummary()
        ticks = cpuTicks()
        let timer = Timer(fire: Date() + 1, interval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let old = ticks
        Task.detached {
            let now = cpuTicks()
            let mem = memorySummary()
            await MainActor.run {
                let total = Double(now.total &- old.total)
                do {   // no animation: it re-lays out the whole panel every frame
                    if total > 0 { self.cpu = Double(now.busy &- old.busy) / total * 100 }
                    self.memory = mem
                }
                self.ticks = now
            }
        }
    }

}

// MARK: - Views

/// Processor, memory and disk, each with a bar.
struct StatsBlock: View {
    @ObservedObject var stats: SystemStats
    @ObservedObject var model: Model

    var body: some View {
        let mem = stats.memory
        let memShare = Double(mem.used) / Double(max(mem.total, 1))
        let memColor: Color = mem.pressure >= 4 ? .red : mem.pressure >= 2 ? .orange : .green
        let diskUsed = model.total - model.free
        VStack(spacing: 10) {
            row("Processor", symbol: "cpu", value: "\(Int(stats.cpu.rounded()))%",
                detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores",
                share: stats.cpu / 100, tint: stats.cpu > 80 ? .red : stats.cpu > 40 ? .orange : .green)
            row("Memory", symbol: "memorychip", value: "\(Int((memShare * 100).rounded()))%",
                detail: String(format: "%.1f of %.0f GB", Double(mem.used) / 1_073_741_824, Double(mem.total) / 1_073_741_824),
                share: memShare, tint: memColor)
            row("Disk", symbol: "internaldrive", value: "\(Int((model.used * 100).rounded()))%",
                detail: "\(gbText(diskUsed)) of \(gbText(model.total)) GB used",
                share: model.used, tint: model.healthColor)
        }
    }

    func row(_ title: String, symbol: String, value: String, detail: String, share: Double, tint: Color) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: Gap.small) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 20)
                Text(title).font(.strong)
                Spacer()
                Text(detail).font(.note).foregroundStyle(.secondary)
                RollingText(text: value, size: FigureSize.small, weight: .bold).frame(width: 42, alignment: .trailing)
            }
            GlowBar(value: min(max(share, 0), 1), tint: tint, height: 6)
        }
    }
}

/// One switch per VPN.
struct VPNBlock: View {
    @ObservedObject var model: Model
    var showTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showTitle { PanelTitle(title: "VPN", symbol: "lock.shield") }
            ForEach(model.vpns) { vpn in
                HStack(spacing: 8) {
                    Circle().fill(vpn.status == "Connected" ? Color.green : vpn.busy ? .orange : .gray.opacity(0.5))
                        .frame(width: 8, height: 8).frame(width: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(vpn.name).lineLimit(1).truncationMode(.middle)
                        Text(vpn.busy ? "\(vpn.status)…" : vpn.status).font(.note).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { vpn.isOn }, set: { _ in model.toggleVPN(vpn) }))
                        .toggleStyle(.macSwitch).labelsHidden()
                        .disabled(vpn.busy)
                }
            }
            if let trouble = model.vpnTrouble {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("“\(trouble.name)” didn't connect. It may need you to sign in in its own app.")
                            .font(.note).fixedSize(horizontal: false, vertical: true)
                        if let id = trouble.appID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                            Button("Open \(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))") {
                                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Menu bar item

/// What the menu bar item shows, chosen in Settings. The defaults are registered in Model.
struct MenuBarChoice {
    var cpu = false, memory = true, disk = true
    /// Percentages beside the rings, or the rings alone.
    var values = true
}

/// Which items MacDoc has in the menu bar.
struct MenuBarItems: Equatable {
    let gauges: Bool, utilities: Bool

    /// Without a gauge to show, the utilities item stands for both, so MacDoc's icon isn't there twice.
    init(wanted: Bool, anyGauge: Bool, utilities: Bool) {
        self.utilities = utilities
        gauges = wanted && (anyGauge || !utilities)
    }
}

/// The menu bar item, in white: a small ring per chosen part (disk, processor, memory) with
/// its icon inside, filled white for what's used over a dark track for what isn't, and its
/// percentage beside it if chosen.
/// A ring turns red when that part needs attention. With nothing to show, MacDoc's icon.
@MainActor
func menuBarImage(model: Model, stats: SystemStats, choice: MenuBarChoice) -> NSImage {
    let mem = stats.memory
    let memShare = Double(mem.used) / Double(max(mem.total, 1))
    var rings: [(icon: String, share: Double, alert: Bool)] = []
    if choice.disk, model.total > 0 { rings.append(("internaldrive", model.used, model.free < warnBelow)) }
    if choice.cpu { rings.append(("cpu", stats.cpu / 100, stats.cpu > 90)) }
    if choice.memory { rings.append(("memorychip", memShare, mem.pressure >= 4)) }
    if rings.isEmpty { return menuBarGlyph() }

    let view = HStack(spacing: choice.values ? 5 : 6) {
        ForEach(rings.indices, id: \.self) { i in
            MenuBarRing(icon: rings[i].icon, share: rings[i].share, alert: rings[i].alert)
            if choice.values {
                Text("\(Int((rings[i].share * 100).rounded()))%")
                    .padding(.trailing, i < rings.count - 1 ? 2 : 0)
            }
        }
    }
    return whiteMenuBarImage(view, says: "MacDoc")
}

/// The Utilities item: MacDoc's icon, a thin line before it when the gauges are on its left, and a green
/// shield after it while a VPN is on.
@MainActor
func utilitiesImage(vpnOn: Bool, besideGauges: Bool) -> NSImage {
    // On its own it's a template, so macOS colours it like the icons beside it.
    if !vpnOn && !besideGauges {
        let icon = menuBarGlyph()
        icon.accessibilityDescription = utilitiesName
        return icon
    }
    return whiteMenuBarImage(HStack(spacing: 6) {
        if besideGauges { Capsule().fill(.white.opacity(0.55)).frame(width: 1, height: 15).padding(.trailing, 3) }
        LogoMark().colorInvert()
        if vpnOn {
            Image(systemName: "shield.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(red: 0.20, green: 0.80, blue: 0.40))
                .overlay(Image(systemName: "shield").font(.system(size: 14, weight: .bold)).foregroundStyle(.white))
        }
    }, says: vpnOn ? "\(utilitiesName), VPN on" : utilitiesName)
}

@MainActor
private func whiteMenuBarImage(_ content: some View, says name: String) -> NSImage {
    let renderer = ImageRenderer(content: content
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .foregroundStyle(.white)
        // A soft edge so the white stays readable on light menu bars too.
        .shadow(color: .black.opacity(0.45), radius: 0.8, y: 0.3)
        .fixedSize()
        .frame(height: 20))
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = false
    image.accessibilityDescription = name
    return image
}

/// A small ring with an icon inside: white for what's used, a dark track for what isn't.
struct MenuBarRing: View {
    let icon: String
    let share: Double
    let alert: Bool

    var body: some View {
        ZStack {
            Circle().stroke(.black.opacity(0.35), lineWidth: 2.2)
            Circle()
                .trim(from: 0, to: min(max(share, 0.02), 1))
                .stroke(alert ? Color.red : .white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: icon)
                .font(.system(size: icon == "cpu" ? 8.5 : 7.5, weight: .bold))
        }
        .frame(width: 18, height: 18)
    }
}

/// MacDoc's icon on its own. A template, so macOS colours it like the icons beside it on any menu bar.
@MainActor
func menuBarGlyph() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18))
    let renderer = ImageRenderer(content: LogoMark())
    for scale in [1.0, 2.0] {   // one per kind of screen, so neither shows a rescaled picture
        renderer.scale = scale
        guard let drawn = renderer.cgImage else { continue }
        let rep = NSBitmapImageRep(cgImage: drawn)
        rep.size = image.size
        image.addRepresentation(rep)
    }
    image.isTemplate = true
    image.accessibilityDescription = "MacDoc"
    return image
}

/// The app icon without its box: its ring pieces, cut where icon/MakeIcon.swift cuts them, and its cross.
/// A menu bar icon has one colour, so there shades stand in for the pieces' colours.
struct LogoMark: View {
    var size: CGFloat = 18
    var colored = false
    private let pieces: [(start: Double, end: Double, shade: Double, color: Color)] =
        [(0, 0.38, 1, Color(red: 0.80, green: 0.28, blue: 1.00)), (0.38, 0.60, 0.72, Color(red: 0.18, green: 0.55, blue: 1.00)),
         (0.60, 0.76, 0.5, Color(red: 0.15, green: 0.82, blue: 0.85)), (0.76, 0.87, 0.85, Color(red: 1.00, green: 0.40, blue: 0.57)),
         (0.87, 1, 0.25, .white.opacity(0.25))]

    var body: some View {
        ZStack {
            ForEach(pieces.indices, id: \.self) { i in
                RingPiece(start: pieces[i].start, end: pieces[i].end)
                    .fill(colored ? pieces[i].color : .black.opacity(pieces[i].shade))
            }
            RoundedRectangle(cornerRadius: size / 36).frame(width: size / 9, height: size * 4 / 9)
            RoundedRectangle(cornerRadius: size / 36).frame(width: size * 4 / 9, height: size / 9)
        }
        .foregroundStyle(colored ? .white : .black)
        .frame(width: size, height: size)
    }
}

/// Part of a ring, from `start` to `end` of a turn, with the same straight gap at both ends whatever its length.
private struct RingPiece: Shape {
    let start: Double, end: Double

    func path(in rect: CGRect) -> Path {
        let outer = rect.width / 2, inner = outer * 6.2 / 9, gap = outer / 9
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let from = (start - 0.25) * 2 * .pi, to = (end - 0.25) * 2 * .pi
        let outerTrim = asin(gap / 2 / outer), innerTrim = asin(gap / 2 / inner)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: .radians(from + outerTrim), endAngle: .radians(to - outerTrim), clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: .radians(to - innerTrim), endAngle: .radians(from + innerTrim), clockwise: true)
        path.closeSubpath()
        return path
    }
}

extension Model {
    /// The menu bar item's hover text: free space, processor and memory.
    var menuBarToolTip: String {
        var lines = [String]()
        if total > 0 { lines.append("\(formatBytes(free)) free of \(formatBytes(total))") }
        let stats = SystemStats.shared
        let mem = stats.memory
        lines.append("Processor \(Int(stats.cpu.rounded()))% · Memory \(String(format: "%.1f of %.0f GB", Double(mem.used) / 1_073_741_824, Double(mem.total) / 1_073_741_824))")
        if isCleaning { lines.append("Cleaning…") }
        return lines.joined(separator: "\n")
    }

    /// The Utilities item's: what it's for, and which VPNs are connected.
    var utilitiesToolTip: String {
        guard !vpns.isEmpty else { return utilitiesName }
        let on = vpns.filter { $0.status == "Connected" }.map(\.name)
        return utilitiesName + "\n" + (on.isEmpty ? "VPN: not connected" : "VPN: \(on.joined(separator: ", ")) connected")
    }
}

/// SwiftUI's menu bar items have no tooltip of their own, so this sets it on each item's button.
/// The buttons appear a moment after launch, so this tries again briefly until they're there.
@MainActor
func setMenuBarToolTips(_ main: String, utilities: String, attempt: Int = 0) {
    func find(_ view: NSView) -> NSButton? {
        if let button = view as? NSButton { return button }
        return view.subviews.lazy.compactMap(find).first
    }
    let buttons = NSApp.windows
        .filter { String(describing: type(of: $0)).contains("StatusBar") }
        .compactMap { $0.contentView.flatMap(find) }
    // The picture's description is all that tells the two apart.
    for button in buttons { button.toolTip = button.image?.accessibilityDescription?.hasPrefix(utilitiesName) == true ? utilities : main }
    if buttons.isEmpty, attempt < 10 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { setMenuBarToolTips(main, utilities: utilities, attempt: attempt + 1) }
    }
}
