// Connected Bluetooth devices and their battery levels.
//
// Two sources: macOS's own Bluetooth report (AirPods, Apple keyboards, mice and
// trackpads, some headphones), and, once you allow Bluetooth for MacDoc, the
// standard battery reading that many other mice, keyboards and headphones share.
// Devices only report a percentage; none says how long it will last.

import CoreBluetooth
import SwiftUI

struct BTLevel: Equatable {
    let label: String       // "" for a single battery, or "Left", "Right", "Case"
    let percent: Int
}

struct BTDevice: Identifiable, Equatable {
    let name: String
    let kind: String
    var levels: [BTLevel]
    var id: String { name }

    var symbol: String {
        let k = kind.lowercased()
        if k.contains("head") || k.contains("ear") { return "headphones" }
        if k.contains("keyboard") { return "keyboard" }
        if k.contains("mouse") { return "computermouse" }
        if k.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if k.contains("speaker") || k.contains("audio") { return "hifispeaker" }
        if k.contains("game") { return "gamecontroller" }
        return "dot.radiowaves.left.and.right"
    }

    var lowest: Int? { levels.map(\.percent).min() }
}

/// Connected devices from macOS's Bluetooth report, with any battery levels it includes.
func connectedBluetoothDevices() -> [BTDevice] {
    guard let data = sh("system_profiler SPBluetoothDataType -json 2>/dev/null").out.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let controllers = json["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
    var devices: [BTDevice] = []
    for controller in controllers {
        for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
            for (name, value) in entry {
                guard let info = value as? [String: Any] else { continue }
                var levels: [BTLevel] = []
                for (key, label) in [("device_batteryLevelMain", ""), ("device_batteryLevel", ""), ("device_batteryLevelLeft", "Left"),
                                     ("device_batteryLevelRight", "Right"), ("device_batteryLevelCase", "Case")] {
                    if let text = info[key] as? String, let percent = Int(text.filter(\.isNumber)) {
                        levels.append(BTLevel(label: label, percent: percent))
                    }
                }
                devices.append(BTDevice(name: name, kind: info["device_minorType"] as? String ?? "", levels: levels))
            }
        }
    }
    return devices.sorted { $0.name < $1.name }
}

// MARK: - Standard Bluetooth battery reading

/// Reads the standard "battery level" that many Bluetooth LE devices share.
final class BLEBatteryReader: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let batteryService = CBUUID(string: "180F")
    private static let batteryLevel = CBUUID(string: "2A19")
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var timer: Timer?
    var onLevel: (String, Int) -> Void = { _, _ in }

    func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        lookForDevices()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.lookForDevices() }
    }

    /// Devices already connected to the Mac that offer a battery reading.
    private func lookForDevices() {
        guard let central, central.state == .poweredOn else { return }
        for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.batteryService]) {
            if peripherals[peripheral.identifier] == nil {
                peripherals[peripheral.identifier] = peripheral
                peripheral.delegate = self
            }
            if peripheral.state == .connected {
                peripheral.discoverServices([Self.batteryService])
            } else {
                central.connect(peripheral)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.batteryService])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] where service.uuid == Self.batteryService {
            peripheral.discoverCharacteristics([Self.batteryLevel], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] where characteristic.uuid == Self.batteryLevel {
            peripheral.readValue(for: characteristic)
            if characteristic.properties.contains(.notify) { peripheral.setNotifyValue(true, for: characteristic) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let byte = characteristic.value?.first, let name = peripheral.name else { return }
        onLevel(name, Int(min(byte, 100)))
    }
}

// MARK: - Monitor

@MainActor
final class BluetoothMonitor: ObservableObject {
    static let shared = BluetoothMonitor()

    @Published var devices: [BTDevice] = []
    /// Whether MacDoc may use Bluetooth to read levels macOS doesn't report itself.
    @Published var bluetoothAllowed = CBManager.authorization == .allowedAlways
    private var bleLevels: [String: Int] = [:]
    private var reported: [BTDevice] = []
    private let reader = BLEBatteryReader()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        reader.onLevel = { [weak self] name, level in
            Task { @MainActor in
                self?.bleLevels[name] = level
                self?.merge()
            }
        }
        // Only start reading if permission was already given, so launching never asks.
        if bluetoothAllowed { reader.start() }
    }

    /// Asks macOS for Bluetooth permission (once), then reads levels.
    func allowBluetooth() {
        reader.start()
        Task {
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                let allowed = CBManager.authorization == .allowedAlways
                if allowed != bluetoothAllowed { withAnimation { bluetoothAllowed = allowed } }
                if CBManager.authorization != .notDetermined { break }
            }
        }
    }

    var permissionDenied: Bool { CBManager.authorization == .denied || CBManager.authorization == .restricted }

    func refresh() {
        Task.detached {
            let devices = connectedBluetoothDevices()
            await MainActor.run {
                self.reported = devices
                self.merge()
            }
        }
    }

    private func merge() {
        var list = reported
        for (name, level) in bleLevels {
            if let i = list.firstIndex(where: { $0.name == name }) {
                if list[i].levels.isEmpty { list[i].levels = [BTLevel(label: "", percent: level)] }
            } else {
                list.append(BTDevice(name: name, kind: "", levels: [BTLevel(label: "", percent: level)]))
            }
        }
        if list != devices { withAnimation(.spring(duration: 0.5)) { devices = list } }
    }
}

// MARK: - Views

/// One device: its icon, name and a bar for each battery it reports.
struct BTDeviceRow: View {
    let device: BTDevice
    var compact = false

    /// In the narrow menu bar panel, earbuds (left, right, case) don't fit beside the name,
    /// so their levels go on a line of their own.
    private var stacked: Bool { compact && device.levels.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: device.symbol).frame(width: 20).foregroundStyle(.secondary)
                Text(device.name).font(compact ? .callout : .callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if device.levels.isEmpty {
                    Text("No level shared").font(.caption).foregroundStyle(.tertiary)
                } else if !stacked {
                    levels
                }
            }
            if stacked { levels.padding(.leading, 30) }
        }
    }

    private var levels: some View {
        HStack(spacing: 10) {
            ForEach(device.levels, id: \.label) { level in
                LevelBar(level: level, width: compact ? 34 : 54)
            }
        }
    }
}

struct LevelBar: View {
    let level: BTLevel
    var width: CGFloat = 54

    var tint: Color { level.percent <= 15 ? .red : level.percent <= 30 ? .orange : .green }

    var body: some View {
        HStack(spacing: 5) {
            if !level.label.isEmpty { Text(level.label.prefix(1)).font(.caption2.bold()).foregroundStyle(.secondary) }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule().fill(tint).frame(width: max(width * CGFloat(level.percent) / 100, 3))
            }
            .frame(width: width, height: 6)
            Text("\(level.percent)%").font(.caption.weight(.semibold)).monospacedDigit().frame(width: 34, alignment: .trailing)
                .contentTransition(.numericText())
        }
        .help(level.label.isEmpty ? "\(level.percent)%" : "\(level.label): \(level.percent)%")
    }
}

/// The list of connected devices, with a one-time button to allow Bluetooth reading.
struct BTDeviceList: View {
    @ObservedObject var bt: BluetoothMonitor
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            if bt.devices.isEmpty {
                Text("No Bluetooth devices connected.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(bt.devices) { BTDeviceRow(device: $0, compact: compact) }
            if !bt.bluetoothAllowed, bt.devices.contains(where: { $0.levels.isEmpty }) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text(bt.permissionDenied ? "Allow MacDoc in Settings → Privacy & Security → Bluetooth to read more levels."
                         : "Many devices share their level only when MacDoc may use Bluetooth.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !bt.permissionDenied {
                        Button("Allow") { bt.allowBluetooth() }.controlSize(.small)
                    }
                }
            }
        }
    }
}

/// The menu bar panel's battery section: this Mac, then each connected device.
struct BatteryBlock: View {
    @ObservedObject private var bt = BluetoothMonitor.shared
    @State private var mac = readBattery()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Batteries", systemImage: "battery.75percent").font(.callout.weight(.semibold))
            if let mac {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer").frame(width: 20).foregroundStyle(.secondary)
                    Text("This Mac").font(.callout)
                    if mac.charging { Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.green) }
                    Spacer(minLength: 6)
                    if let minutes = mac.minutesLeft {
                        Text("\(minutes / 60)h \(minutes % 60)m").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    LevelBar(level: BTLevel(label: "", percent: mac.percent), width: 34)
                }
            }
            BTDeviceList(bt: bt, compact: true)
        }
        .onAppear { mac = readBattery(); bt.refresh() }
    }
}
