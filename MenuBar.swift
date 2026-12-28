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
    @Published var vpns: [VPNService] = []
    /// A VPN that didn't connect from here (it may need its own app to sign in).
    @Published var vpnTrouble: VPNService?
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
            let vpns = listVPNs()
            await MainActor.run {
                let total = Double(now.total &- old.total)
                withAnimation(.spring(duration: 0.5)) {
                    if total > 0 { self.cpu = Double(now.busy &- old.busy) / total * 100 }
                    self.memory = mem
                    self.vpns = vpns
                }
                self.ticks = now
            }
        }
    }

    func toggle(_ vpn: VPNService) {
        vpnTrouble = nil
        let turnOn = !vpn.isOn
        Task.detached {
            sh("scutil --nc \(turnOn ? "start" : "stop") \(q(vpn.id))")
            // Give it a moment; VPN apps that need a sign-in won't connect from here.
            for _ in 0..<6 {
                try? await Task.sleep(for: .seconds(1))
                let now = listVPNs().first { $0.id == vpn.id }
                await MainActor.run { withAnimation { self.vpns = self.vpns.map { $0.id == vpn.id ? (now ?? $0) : $0 } } }
                if let now, now.isOn == turnOn, !now.busy { return }
            }
            if turnOn { await MainActor.run { withAnimation { self.vpnTrouble = vpn } } }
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
                Text(value).font(.callout.bold()).monospacedDigit().frame(width: 42, alignment: .trailing)
                    .contentTransition(.numericText())
            }
            GlowBar(value: min(max(share, 0), 1), tint: tint, height: 6)
        }
    }
}

/// One switch per VPN.
struct VPNBlock: View {
    @ObservedObject var stats: SystemStats

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("VPN", systemImage: "lock.shield").font(.callout.weight(.semibold))
            ForEach(stats.vpns) { vpn in
                HStack(spacing: 8) {
                    Circle().fill(vpn.status == "Connected" ? Color.green : vpn.busy ? .orange : .gray.opacity(0.5))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(vpn.name).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(vpn.busy ? "\(vpn.status)…" : vpn.status).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { vpn.isOn }, set: { _ in stats.toggle(vpn) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        .disabled(vpn.busy)
                }
            }
            if let trouble = stats.vpnTrouble {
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

// MARK: - Menu bar icon

/// The menu bar item: free space, plus a shield when VPNs are set up: filled with a
/// tick while at least one is connected, crossed out while none is. Drawn as one
/// template image so macOS tints it like the other menu bar icons.
@MainActor
func menuBarImage(symbol: String, text: String, vpn: Bool?) -> NSImage {
    let view = HStack(spacing: 4) {
        Image(systemName: symbol)
        if !text.isEmpty { Text(text) }
        if let vpn {
            Image(systemName: vpn ? "checkmark.shield.fill" : "shield.slash")
                .padding(.leading, 3)
        }
    }
    .font(.system(size: 13, weight: .medium))
    .foregroundStyle(.black)
    .fixedSize()
    .frame(height: 16)
    let renderer = ImageRenderer(content: view)
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = true
    return image
}
