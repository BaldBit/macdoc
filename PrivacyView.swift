// The camera and microphone: their card on the Utilities page, and their rows in the menu bar panel.

import SwiftUI

/// The live status. Read only while something shows it.
@MainActor
final class CaptureMonitor: ObservableObject {
    static let shared = CaptureMonitor()
    @Published var use = CaptureUse()
    /// The camera is on again, but open apps couldn't be told.
    @Published var untold = false
    @Published var switchFailed = false
    /// Since when System Settings has been open for you to install or remove the profile.
    @Published var askedAt: Date?
    @Published var removingProfile = false
    var ownProfile: Bool { UserDefaults.standard.bool(forKey: CameraOffProfile.offeredKey) }
    /// Open apps whose picture was running when the camera was switched off, and still is. macOS has no way to end it.
    @Published var stillFilming: [FilmingApp] = []
    @Published var finding = false
    @Published var quitting = false
    /// Counts the switches, so that a reading begun before one can't undo what it shows.
    fileprivate var switches = 0

    func watch(model: Model) async {
        while !Task.isCancelled {
            let before = switches
            let now = await Task.detached { captureUse() }.value
            if switches == before, now != use {
                let unlocked = use.camera == .locked && now.camera == .on
                if now.camera != use.camera { askedAt = nil }
                use = now
                if unlocked { tellApps(model: model) }
            }
            if let asked = askedAt, Date().timeIntervalSince(asked) > CameraOffProfile.offerLasts { askedAt = nil }
            if !stillRunning, !stillFilming.isEmpty { stillFilming = [] }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    var stillRunning: Bool { use.camera != .on && use.cameraOn }

    /// Runs while a picture goes on after the switch: looks back for who started it, then keeps up with changes.
    func watchFilming() async {
        finding = true
        defer { finding = false }
        // Reading less of the log is much quicker, and most pictures haven't run for long.
        for minutes in [2, 30, 180] {
            let apps = await filming(lastMinutes: minutes)
            if Task.isCancelled { return }
            if let apps { stillFilming = apps; break }
        }
        finding = false
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(8))
            if Task.isCancelled { return }
            if let apps = await filming(lastMinutes: 1), !Task.isCancelled { stillFilming = apps }
        }
    }

    private func filming(lastMinutes: Int) async -> [FilmingApp]? {
        guard let ids = await Task.detached(operation: { cameraUsers(lastMinutes: lastMinutes) }).value else { return nil }
        let apps = ids.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.compactMap { app in
            app.bundleURL.map { url in let app = owner(of: url.path + "/"); return FilmingApp(path: app.key, name: app.name) }
        }
        return Set(apps).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func quitFilming(model: Model) {
        let apps = stillFilming
        quitting = true
        Task {
            await withTaskGroup(of: Void.self) { group in
                for app in apps { group.addTask { _ = await quitApp(at: app.path) } }
            }
            let open = apps.filter { !runningCopies(of: $0.path).isEmpty }
            for app in apps { model.log(open.contains(app) ? "\(app.name) didn't quit, and may still use the camera" : "Quit \(app.name) to stop its camera picture") }
            stillFilming = open
            quitting = false
        }
    }

    func turn(on: Bool, model: Model) {
        switches += 1
        (switchFailed, untold, askedAt) = (false, false, nil)
        // Only you can install or remove a profile, so the switch moves once you have.
        if use.camera == .locked { return ownProfile ? removeProfile(model: model) : askToRemove() }
        if !on && CameraMethod.chosen == .profile { return offerProfile(model: model) }
        switchFailed = !turnCamera(on: on)
        use.camera = cameraSwitch()
        if on && !switchFailed { tellApps(model: model) }
        model.log(switchFailed ? "Couldn't turn the camera \(on ? "on" : "off")" : "Turned the camera \(on ? "on" : "off") for every app")
    }
}

@MainActor
private extension CaptureMonitor {
    func offerProfile(model: Model) {
        Task {
            do {
                askedAt = Date()
                try await CameraOffProfile.offer()
                UserDefaults.standard.set(true, forKey: CameraOffProfile.offeredKey)
                model.log("Opened System Settings to install \(CameraOffProfile.name)")
            } catch {
                (askedAt, switchFailed) = (nil, true)
                model.log("Couldn't open the camera profile: \(error.localizedDescription)")
            }
        }
    }

    func askToRemove() {
        askedAt = Date()
        CameraOffProfile.openSettings()
    }

    func removeProfile(model: Model) {
        guard !removingProfile else { return }
        removingProfile = true
        Task {
            let removal = await Task.detached { CameraOffProfile.remove() }.value
            removingProfile = false
            switch removal {
            case .cancelled: break
            case .failed:
                model.log("Couldn't remove \(CameraOffProfile.name), so opened System Settings")
                askToRemove()
            case .removed:
                model.log("Removed \(CameraOffProfile.name)")
                // Unless the watch saw it first, and told them.
                if use.camera == .locked {
                    switches += 1
                    use.camera = cameraSwitch()
                    tellApps(model: model)
                }
            }
        }
    }

    func tellApps(model: Model) {
        UserDefaults.standard.removeObject(forKey: CameraOffProfile.offeredKey)
        let this = switches
        Task {
            let told = await Task.detached { announceCamera() }.value
            if this == switches { untold = !told }
            if !told { model.log("Couldn't tell open apps that the camera is on again") }
        }
    }
}

struct FilmingApp: Hashable {
    let path: String, name: String
}

/// Quits the apps whose picture is still running. Their names are on it, as quitting also ends a call.
struct QuitFilmingButton: View {
    @ObservedObject var monitor: CaptureMonitor
    let model: Model

    var body: some View {
        let names = monitor.stillFilming.map(\.name).formatted(.list(type: .and))
        if !monitor.stillFilming.isEmpty {
            Button(monitor.quitting ? "Quitting…" : "Quit \(names)") { monitor.quitFilming(model: model) }
                .lineLimit(1).disabled(monitor.quitting)
                .help("Stops the picture, and ends a call you're in. Quits \(names).")
        } else if monitor.finding {
            Text("Looking for the app…").font(.note).foregroundStyle(.secondary)
        }
    }
}

private extension CaptureUse {
    func isOn(_ kind: CaptureKind) -> Bool { kind == .camera ? cameraOn : !microphone.isEmpty }
    func symbol(_ kind: CaptureKind) -> String { kind == .camera && camera != .on && !cameraOn ? "video.slash.fill" : kind.symbol }
    func text(_ kind: CaptureKind) -> String { kind == .camera ? cameraText : microphoneText }
}

private extension CaptureKind {
    /// The colours of macOS's own dots in the menu bar.
    var tint: Color { self == .camera ? .green : .orange }
}

/// Both at a glance, for the menu bar panel, with the camera's switch.
struct CaptureBlock: View {
    @ObservedObject var model: Model
    @ObservedObject private var monitor = CaptureMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            cameraRow
            row(CaptureKind.microphone.rawValue, symbol: CaptureKind.microphone.symbol,
                tint: monitor.use.isOn(.microphone) ? CaptureKind.microphone.tint : nil, monitor.use.text(.microphone))
        }
        .task { await monitor.watch(model: model) }
        .task(id: monitor.stillRunning) { if monitor.stillRunning { await monitor.watchFilming() } }
    }

    var cameraRow: some View {
        let use = monitor.use, note = cameraNote
        return HStack(spacing: Gap.small) {
            Image(systemName: use.symbol(.camera)).foregroundStyle(use.cameraOn ? CaptureKind.camera.tint : .secondary).font(.symbol).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(CaptureKind.camera.rawValue).font(.strong)
                Text(note.text).font(.note).foregroundStyle(note.warns ? .orange : .secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(note.text)
                if monitor.stillRunning { QuitFilmingButton(monitor: monitor, model: model).controlSize(.small).padding(.top, 3) }
            }
            Spacer()
            Toggle("Camera for every app", isOn: Binding(get: { use.camera == .on }, set: { monitor.turn(on: $0, model: model) }))
                .toggleStyle(.macSwitch).labelsHidden().tint(.green)
                .help(use.camera == .on ? "Turn the camera off for every app" : use.camera == .off || monitor.ownProfile ? "Turn the camera back on" : "Remove the profile in System Settings")
                .disabled(monitor.removingProfile)
        }
    }

    private var cameraNote: (text: String, warns: Bool) {
        if monitor.switchFailed { return ("macOS didn't change it. Try again.", true) }
        if monitor.askedAt != nil { return (monitor.use.camera == .on ? "Install the profile in System Settings" : "Remove the profile in System Settings", false) }
        if monitor.stillRunning { return ("A picture that was already on is still running", true) }
        if monitor.use.camera == .locked { return ("Kept off by a profile", false) }
        if monitor.untold { return ("Reopen apps that don't find it", false) }
        return (monitor.use.cameraText, false)
    }

    func row(_ title: String, symbol: String, tint: Color?, _ text: String) -> some View {
        HStack(spacing: Gap.small) {
            Image(systemName: symbol).foregroundStyle(tint ?? .secondary).font(.symbol).frame(width: 20)
            Text(title).font(.strong)
            Spacer()
            Text(text).font(.note).foregroundStyle(tint == nil ? .secondary : .primary).lineLimit(1).help(text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The camera and microphone card of the Utilities page.
struct PrivacyView: View {
    @ObservedObject var model: Model
    @ObservedObject private var monitor = CaptureMonitor.shared
    @AppStorage(CameraMethod.setting) private var method = CameraMethod.quick

    var body: some View {
        let camera = monitor.use.camera
        return Card(title: "Camera & Microphone", symbol: CaptureKind.camera.symbol) {
            row(.camera, cameraNote(camera)) {
                if camera != .on && monitor.use.cameraOn {
                    Label("A picture that was already on is still running. Quit the app to stop it, which also ends a call, or turn the camera off inside it.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.note).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                    QuitFilmingButton(monitor: monitor, model: model).padding(.top, 3)
                }
                if monitor.askedAt != nil {
                    Label(camera == .on ? "In System Settings, double-click \(CameraOffProfile.name) and choose Install."
                              : "In System Settings, select the profile and click the minus button.", systemImage: "gearshape.fill")
                        .font(.note).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                }
                if monitor.untold {
                    Label("Reopen apps that don't find the camera.", systemImage: "arrow.clockwise").font(.note).foregroundStyle(.secondary)
                }
                if monitor.switchFailed {
                    Label("macOS didn't change it. Try again.", systemImage: "exclamationmark.triangle.fill").font(.note).foregroundStyle(.orange)
                }
            } buttons: {
                switch camera {
                case .on: Button("Turn camera off") { monitor.turn(on: false, model: model) }.buttonStyle(PrimaryButtonStyle(colors: .warning))
                    .help("Turn the camera off for every app")
                case .off: Button("Turn camera on") { monitor.turn(on: true, model: model) }
                case .locked where monitor.ownProfile:
                    Button("Turn camera on") { monitor.turn(on: true, model: model) }.disabled(monitor.removingProfile)
                case .locked:
                    Button("Open Device Management") { monitor.turn(on: true, model: model) }
                }
            }
            Divider()
            row(.microphone, "Choose in System Settings which apps may listen.") {} buttons: {}
        }
        .task { await monitor.watch(model: model) }
        .task(id: monitor.stillRunning) { if monitor.stillRunning { await monitor.watchFilming() } }
    }

    /// What it is, who uses it now, and its buttons.
    private func row(_ kind: CaptureKind, _ note: String, @ViewBuilder more: () -> some View, @ViewBuilder buttons: () -> some View) -> some View {
        let on = monitor.use.isOn(kind)
        return HStack(spacing: 12) {
            Image(systemName: monitor.use.symbol(kind)).font(.symbolMedium).foregroundStyle(on ? kind.tint : .secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(kind.rawValue).font(.strong)
                    Text(monitor.use.text(kind)).font(.noteStrong).lineLimit(1)
                        .foregroundStyle(on ? kind.tint : .secondary).help(monitor.use.text(kind))
                }
                Text(note).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                more()
            }
            Spacer(minLength: 12)
            buttons()
            settingsButton(kind)
        }
    }

    private func settingsButton(_ kind: CaptureKind) -> some View {
        Button("Open Settings") { kind.openSettings() }
            .help("Switch apps on or off for the \(kind.rawValue.lowercased()) in System Settings")
            .accessibilityLabel("Open \(kind.rawValue) in System Settings")
    }

    func cameraNote(_ camera: CameraSwitch) -> String {
        switch camera {
        case .on where method == .profile: "To turn it off, you install a profile in System Settings. No app can start the camera until you remove it."
        case .on: "Turn it off and no app can start it, even one you allowed, until you turn it back on. No sticker needed."
        case .off: "No app can start it until you turn it back on. The microphone still works."
        case .locked where monitor.ownProfile: "MacDoc's profile keeps it off. Turning it on asks for an administrator's password."
        case .locked: "A profile on this Mac keeps it off. Remove the profile under General → Device Management to turn it back on."
        }
    }
}
