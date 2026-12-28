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
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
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
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                Text(detail).font(.caption).foregroundStyle(.secondary)
                RollingText(text: value, size: 13, weight: .bold).frame(width: 42, alignment: .trailing)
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
            if showTitle { Label("VPN", systemImage: "lock.shield").font(.callout.weight(.semibold)) }
            ForEach(model.vpns) { vpn in
                HStack(spacing: 8) {
                    Circle().fill(vpn.status == "Connected" ? Color.green : vpn.busy ? .orange : .gray.opacity(0.5))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(vpn.name).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(vpn.busy ? "\(vpn.status)…" : vpn.status).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { vpn.isOn }, set: { _ in model.toggleVPN(vpn) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        .disabled(vpn.busy)
                }
            }
            if let trouble = model.vpnTrouble {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("“\(trouble.name)” didn't connect. It may need you to sign in in its own app.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                        if let id = trouble.appID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                            Button("Open \(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))") {
                                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                            }
                            .buttonStyle(.borderless).font(.caption)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Menu bar item

/// The menu bar item, in white: MacDoc's icon, then a ring each for the disk (HD), processor
/// (CPU) and memory (RAM) with its figure beside it, then a green shield while a VPN is on
/// (nothing while none is). A ring turns red when that part needs attention.
@MainActor
func menuBarImage(model: Model, stats: SystemStats) -> NSImage {
    let mem = stats.memory
    let memShare = Double(mem.used) / Double(max(mem.total, 1))
    let view = HStack(spacing: 6) {
        MenuBarGlyph()
        if model.total > 0 {
            MenuBarRing(label: "HD", share: model.used, alert: model.free < warnBelow)
            Text("\(model.free / gb) GB")
        }
        MenuBarRing(label: "CPU", share: stats.cpu / 100, alert: stats.cpu > 90)
        Text("\(Int(stats.cpu.rounded()))%")
        MenuBarRing(label: "RAM", share: memShare, alert: mem.pressure >= 4)
        Text("\(Int((memShare * 100).rounded()))%")
        if model.vpnConnected == true {
            Image(systemName: "shield.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(red: 0.20, green: 0.80, blue: 0.40))
                .overlay(Image(systemName: "shield").font(.system(size: 14, weight: .bold)).foregroundStyle(.white))
        }
    }
    .font(.system(size: 12, weight: .semibold).monospacedDigit())
    .foregroundStyle(.white)
    // A soft edge so the white stays readable on light menu bars too.
    .shadow(color: .black.opacity(0.45), radius: 0.8, y: 0.3)
    .fixedSize()
    .frame(height: 22)
    let renderer = ImageRenderer(content: view)
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = false
    return image
}

/// MacDoc's icon in white: the segmented disk ring with the cross in the middle.
struct MenuBarGlyph: View {
    private let segments: [(Double, Double)] = [(0.0, 0.38), (0.38, 0.60), (0.60, 0.76), (0.76, 0.86)]

    var body: some View {
        ZStack {
            ForEach(0..<segments.count, id: \.self) { i in
                Circle()
                    .trim(from: segments[i].0 + 0.035, to: segments[i].1 - 0.035)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3.2, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            RoundedRectangle(cornerRadius: 0.6).frame(width: 3, height: 9)
            RoundedRectangle(cornerRadius: 0.6).frame(width: 9, height: 3)
        }
        .frame(width: 18, height: 18)
    }
}

/// A small ring filled to how much is used, with its name inside.
struct MenuBarRing: View {
    let label: String
    let share: Double
    let alert: Bool

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.35), lineWidth: 1.6)
            Circle()
                .trim(from: 0, to: min(max(share, 0.02), 1))
                .stroke(alert ? Color.red : .white, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(label)
                .font(.system(size: 7.5, weight: .heavy).width(.condensed))
        }
        .frame(width: 22, height: 22)
    }
}

extension Model {
    /// The menu bar item's hover text: free space, and which VPNs are connected.
    var menuBarToolTip: String {
        var lines = [String]()
        if total > 0 { lines.append("\(formatBytes(free)) free of \(formatBytes(total))") }
        let stats = SystemStats.shared
        let mem = stats.memory
        lines.append("Processor \(Int(stats.cpu.rounded()))% · Memory \(String(format: "%.1f of %.0f GB", Double(mem.used) / 1_073_741_824, Double(mem.total) / 1_073_741_824))")
        if isCleaning { lines.append("Cleaning…") }
        if !vpns.isEmpty {
            let on = vpns.filter { $0.status == "Connected" }.map(\.name)
            lines.append(on.isEmpty ? "VPN: not connected" : "VPN: \(on.joined(separator: ", ")) connected")
        }
        return lines.joined(separator: "\n")
    }
}

/// SwiftUI's menu bar item has no tooltip of its own, so this sets it on the item's button.
/// The button appears a moment after launch, so this tries again briefly until it's there.
@MainActor
func setMenuBarToolTip(_ tip: String, attempt: Int = 0) {
    func find(_ view: NSView) -> NSButton? {
        if let button = view as? NSButton { return button }
        return view.subviews.lazy.compactMap(find).first
    }
    let buttons = NSApp.windows
        .filter { String(describing: type(of: $0)).contains("StatusBar") }
        .compactMap { $0.contentView.flatMap(find) }
    buttons.forEach { $0.toolTip = tip }
    if buttons.isEmpty, attempt < 10 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { setMenuBarToolTip(tip, attempt: attempt + 1) }
    }
}
