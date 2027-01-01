// The Utilities tab and its menu bar panel: small everyday controls for the Mac, apart from
// MacDoc's own work of watching and cleaning.

import SwiftUI

let utilitiesSymbol = "wrench.and.screwdriver.fill"
/// The menu bar item's name.
let utilitiesName = "MacDoc Utilities"

/// Charge Limit came with macOS 26.4, for Apple silicon only.
private var hasChargeLimit: Bool {
    #if arch(arm64)
    if #available(macOS 26.4, *) { return true }
    #endif
    return false
}

// MARK: - The tab

struct UtilitiesView: View {
    @ObservedObject var model: Model
    var openSettings: () -> Void
    @State private var mac = readBattery()
    /// As macOS shows it; until it's read, or where there's none, the battery's own figure.
    @State private var health: Int?
    @State private var alwaysFull = false
    @State private var showTip = false
    @AppStorage("chargeLimitTipSeen") private var tipSeen = false
    @ObservedObject private var bt = BluetoothMonitor.shared
    @AppStorage(Clipboard.setting) private var clipboard = false

    var body: some View {
        Page {
            HStack(spacing: Gap.cards) {
                Card(title: "Volume", symbol: "speaker.wave.2.fill") { VolumeList(wide: true) }
                VStack(spacing: Gap.cards) {
                    Card(title: "Keep awake", symbol: "cup.and.saucer.fill") { KeepAwakeButton(titled: false) }
                    Card(title: "Clipboard", symbol: "doc.on.clipboard") { clipboardRow }
                }
                .frame(width: 340)
            }
            .fixedSize(horizontal: false, vertical: true)   // both as tall as the taller one
            HStack(spacing: Gap.cards) {
                batteryCard
                if !model.vpns.isEmpty { vpnCard.frame(width: 340) }
            }
            .fixedSize(horizontal: false, vertical: true)
            PrivacyView(model: model)
        }
        .onAppear { model.checkVPN(); bt.refresh() }
        .task {
            guard mac != nil else { return }
            health = await Task.detached { reportedBatteryHealth() }.value
            guard hasChargeLimit, !tipSeen else { return }
            let week = Date().addingTimeInterval(-Double(HistoryStore.days) * 86400)
            let full = await Task.detached { staysFull(HistoryStore().load(since: week)) }.value
            withAnimation(.spring(duration: 0.4)) { alwaysFull = full }
        }
        .task {
            while !Task.isCancelled {
                mac = readBattery()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var clipboardRow: some View {
        HStack(spacing: 10) {
            Text(clipboard ? "Press ⌘⇧V in any app to see what you copied before." : "Clipboard history is off.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if clipboard { Button("Open") { ClipboardPopup.shared.open() }.accessibilityLabel("Open the clipboard history") }
            else { Button("Settings", action: openSettings).accessibilityLabel("Open Settings to turn on clipboard history") }
        }
    }

    private var vpnCard: some View {
        let on = model.vpns.filter(\.isOn).count
        return Card(title: "VPN", symbol: "lock.shield", accessory: {
            Text(on > 0 ? "\(on) connected" : "Not connected").font(.noteStrong)
                .foregroundStyle(on > 0 ? .green : .secondary)
        }) { VPNBlock(model: model, showTitle: false) }
    }

    private var batteryCard: some View {
        Card(title: "Batteries", symbol: "battery.75percent", accessory: {
            // Gone as soon as a limit holds the battery below full.
            if alwaysFull, !tipSeen, let mac, mac.onPower, mac.percent >= 95 {
                Button { showTip = true } label: { Label("Your Mac is almost always full", systemImage: "lightbulb.fill") }
                    .controlSize(.small)
                    .popover(isPresented: $showTip, arrowEdge: .bottom) { chargeLimitTip }
                    .transition(.opacity)
            } else {
                Text("\(bt.devices.count) device\(bt.devices.count == 1 ? "" : "s")")
            }
        }) {
            VStack(alignment: .leading, spacing: 12) {
                if let mac {
                    macBattery(mac)
                    Divider()
                }
                BTDeviceList(bt: bt)
            }
        }
    }

    private func macBattery(_ b: BatteryInfo) -> some View {
        let tint: Color = b.percent <= 15 && !b.onPower ? .red : b.percent <= 30 && !b.onPower ? .orange : .green
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: Gap.cards) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This Mac · \(b.charging ? "Charging" : b.onPower ? "On power" : "On battery")").font(.note)
                        .foregroundStyle(b.charging || b.onPower ? .green : .secondary)
                    BigValue(value: "\(b.percent)", unit: "%", size: FigureSize.medium)
                }
                Spacer(minLength: 0)
                if let minutes = b.minutesLeft { fact(b.charging ? "Until full" : "Time left", "\(minutes / 60)h \(minutes % 60)m") }
                if let health = health ?? b.health { fact("Health", "\(health)%") }
                if let cycles = b.cycles { fact("Cycles", "\(cycles)") }
            }
            // The battery itself, filling to the charge level.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.07))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [tint.opacity(0.6), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(b.percent) / 100)
                                        }
            }
            .frame(height: 10)
        }
    }

    private var chargeLimitTip: some View {
        VStack(alignment: .leading, spacing: Gap.medium) {
            Text("Your Mac is almost always full").font(.heading)
            Text("A battery kept at 100% ages faster, even when you don't use it. A charge limit of 80% helps it last longer.")
                .fixedSize(horizontal: false, vertical: true)
            Text("In Battery settings, click ⓘ next to Charging. Raise the limit before a day without the cable.")
                .font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Gap.small) {
                Button("Don't Show Again") {
                    showTip = false
                    withAnimation(.spring(duration: 0.4)) { tipSeen = true }
                }
                Spacer(minLength: 0)
                Button("Battery Settings") {
                    showTip = false
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .sheet(width: 340)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.note).foregroundStyle(.secondary)
            Text(value).font(.strong).monospacedDigit()
        }
    }
}

// MARK: - The menu bar panel

/// The panel of MacDoc's only item, when no gauges are chosen: both parts, one at a time.
struct CombinedPanel: View {
    enum Part { case utilities, system }
    @ObservedObject var model: Model
    @State private var part = Part.utilities

    var body: some View {
        TabPage(selection: $part, tabs: [
            PageTab(value: .utilities, title: "Utilities", symbol: utilitiesSymbol),
            PageTab(value: .system, title: "System", symbol: "gauge.with.dots.needle.67percent"),
        ], hugs: true) {
            switch part {
            case .utilities: UtilitiesPanel(model: model, titled: false)
            case .system: MenuPanel(model: model)
            }
        }
        .padding(Gap.small)
        .fixedSize()
    }
}

struct UtilitiesPanel: View {
    @ObservedObject var model: Model
    /// Not under the tabs, which say it already.
    var titled = true
    @AppStorage(Clipboard.setting) private var clipboard = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.medium) {
            if titled || clipboard {
                HStack {
                    if titled { CardTitle(title: "Utilities", symbol: utilitiesSymbol) }
                    Spacer()
                    if clipboard {
                        Button {
                            dismiss()
                            // Once this panel has let go of the keyboard.
                            DispatchQueue.main.async { ClipboardPopup.shared.open() }
                        } label: { Label("Clipboard", systemImage: "doc.on.clipboard") }
                            .help("Open the clipboard history (⌘⇧V)")
                    }
                }
                Divider()
            }
            VStack(alignment: .leading, spacing: 8) {
                PanelTitle(title: "Volume", symbol: "speaker.wave.2.fill")
                VolumeList()
            }
            Divider()
            KeepAwakeButton()
            Divider()
            CaptureBlock(model: model)
            if !model.vpns.isEmpty {
                Divider()
                VPNBlock(model: model)
            }
            Divider()
            BatteryBlock()
            Divider()
            Button {
                dismiss()
                model.askedTab = .utilities
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Utilities", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { model.checkVPN() }
    }
}
