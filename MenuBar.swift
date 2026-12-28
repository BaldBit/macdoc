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

/// The menu bar item, as on the website: a soft pill with the free space, and a dot for
/// VPNs (green and glowing while one is connected, grey while none is; no dot without VPNs).
/// It's drawn in colour, so it follows the menu bar's light or dark look itself.
struct MenuBarLabel: View {
    @ObservedObject var model: Model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(nsImage: menuBarImage(
            symbol: model.isCleaning ? "sparkles" : model.lowSpace ? "exclamationmark.triangle.fill" : "internaldrive",
            text: model.total > 0 ? "\(model.free / gb) GB" : "",
            vpn: model.vpnConnected,
            warn: model.lowSpace && !model.isCleaning,
            dark: scheme == .dark))
    }
}

@MainActor
func menuBarImage(symbol: String, text: String, vpn: Bool?, warn: Bool, dark: Bool) -> NSImage {
    let ink: Color = dark ? .white : .black
    let view = HStack(spacing: 5) {
        if let vpn {
            Circle()
                .fill(vpn ? Color.green : ink.opacity(0.35))
                .frame(width: 6, height: 6)
                .shadow(color: vpn ? .green : .clear, radius: 2.5)
        }
        Image(systemName: symbol)
            .foregroundStyle(warn ? Color.orange : ink)
        if !text.isEmpty { Text(text).monospacedDigit() }
    }
    .font(.system(size: 12.5, weight: .semibold))
    .foregroundStyle(ink)
    .padding(.horizontal, 7)
    .frame(height: 18)
    .background(ink.opacity(dark ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    .padding(.vertical, 2)
    .fixedSize()
    let renderer = ImageRenderer(content: view)
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = false
    return image
}
