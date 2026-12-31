// The Camera & Mic screen, the sheet that removes an app's access, and the menu bar panel's status.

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
            Text("Looking for the app…").font(.caption).foregroundStyle(.secondary)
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
        return HStack(spacing: 6) {
            Image(systemName: use.symbol(.camera)).foregroundStyle(use.cameraOn ? CaptureKind.camera.tint : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(CaptureKind.camera.rawValue).font(.callout.weight(.semibold))
                Text(note.text).font(.caption2).foregroundStyle(note.warns ? .orange : .secondary)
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
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint ?? .secondary).frame(width: 18)
            Text(title).font(.callout.weight(.semibold))
            Spacer()
            Text(text).font(.caption).foregroundStyle(tint == nil ? .secondary : .primary).lineLimit(1).help(text)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PrivacyView: View {
    @ObservedObject var model: Model
    @ObservedObject private var monitor = CaptureMonitor.shared
    @State private var access: CaptureAccess?
    @State private var removing: CaptureApp?
    @AppStorage(CameraMethod.setting) private var method = CameraMethod.quick
    /// Removed since the list was read, for when macOS doesn't say who has access.
    @State private var removed: [String: Set<CaptureKind>] = [:]

    /// The sample list is for the website's pictures.
    init(model: Model, access: CaptureAccess? = nil) {
        self.model = model
        _access = State(initialValue: access)
    }

    /// Only up to macOS 26, where Full Disk Access makes the difference.
    private var accessWouldHelp: Bool {
        if #available(macOS 27, *) { return false }
        return !model.hasFullDiskAccess
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) { ForEach(CaptureKind.allCases, id: \.self) { status($0) } }
                    .fixedSize(horizontal: false, vertical: true)
                cameraCard
                if accessWouldHelp { FullDiskAccessCard(model: model) }
                if let access { list(access) } else {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Looking at your apps…").foregroundStyle(.secondary) }
                }
            }
            .padding(24)
        }.themedScroll()
        .task { await monitor.watch(model: model) }
        .task(id: monitor.stillRunning) { if monitor.stillRunning { await monitor.watchFilming() } }
        .task { if access == nil { await load() } }
        .sheet(item: $removing) { app in
            RemoveAccessSheet(app: app, model: model) { kinds in
                removed[app.id, default: []].formUnion(kinds)
                if access?.certain == true { Task { await load() } }
            }
        }
    }

    func load() async {
        let found = await Task.detached { captureAccess() }.value
        withAnimation { access = found }
    }

    var cameraCard: some View {
        let camera = monitor.use.camera
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(camera == .on ? "Turn the camera off for every app" : "The camera is off for every app").font(.headline)
                Text(cameraNote(camera)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if camera != .on && monitor.use.cameraOn {
                    Label("A picture that was already on is still running. Quit the app to stop it, which also ends a call, or turn the camera off inside it.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                    QuitFilmingButton(monitor: monitor, model: model).padding(.top, 3)
                }
                if monitor.askedAt != nil {
                    Label(camera == .on ? "In System Settings, double-click \(CameraOffProfile.name) and choose Install."
                              : "In System Settings, select the profile and click the minus button.", systemImage: "gearshape.fill")
                        .font(.callout).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                }
                if monitor.untold {
                    Label("Reopen apps that don't find the camera.", systemImage: "arrow.clockwise").font(.callout).foregroundStyle(.secondary)
                }
                if monitor.switchFailed {
                    Label("macOS didn't change it. Try again.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            switch camera {
            case .on: Button("Turn camera off") { monitor.turn(on: false, model: model) }.buttonStyle(PrimaryButtonStyle(colors: [.orange, .red]))
            case .off: Button("Turn camera on") { monitor.turn(on: true, model: model) }
            case .locked where monitor.ownProfile:
                Button("Turn camera on") { monitor.turn(on: true, model: model) }.disabled(monitor.removingProfile)
            case .locked:
                Button("Open Settings") { monitor.turn(on: true, model: model) }
                    .accessibilityLabel("Open Device Management in System Settings")
            }
        }
        .panel(highlight: camera == .on ? nil : .red)
    }

    func cameraNote(_ camera: CameraSwitch) -> String {
        switch camera {
        case .on where method == .profile: "You install a profile in System Settings. No app can start the camera until you remove it."
        case .on: "No app can start it, even one you allowed, until you turn it back on. No sticker needed."
        case .off: "No app can start it until you turn it back on. The microphone still works."
        case .locked where monitor.ownProfile: "MacDoc's profile keeps it off. Turning it on asks for an administrator's password."
        case .locked: "A profile on this Mac keeps it off. Remove the profile under General → Device Management to turn it back on."
        }
    }

    func status(_ kind: CaptureKind) -> some View {
        let on = monitor.use.isOn(kind)
        return HStack(spacing: 14) {
            Image(systemName: monitor.use.symbol(kind)).font(.title2).foregroundStyle(on ? kind.tint : .secondary)
                .frame(width: 44, height: 44)
                .background((on ? kind.tint : .white).opacity(on ? 0.18 : 0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.rawValue).font(.headline)
                Text(monitor.use.text(kind)).font(.callout).foregroundStyle(on ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Open Settings") { kind.openSettings() }
                .help("Switch apps on or off for the \(kind.rawValue.lowercased()) in System Settings")
                .accessibilityLabel("Open \(kind.rawValue) in System Settings")
        }
        .frame(maxHeight: .infinity)
        .panel(highlight: on ? kind.tint : nil)
    }

    @ViewBuilder func list(_ access: CaptureAccess) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(access.certain ? "Apps with access" : "Apps that can ask for access").font(.title3.bold())
                Text(access.certain
                     ? "Remove an app's access and it has to ask you again. To keep it blocked, choose Don't Allow when it asks."
                     : "These apps are made to use the camera or microphone. \(accessWouldHelp ? "With Full Disk Access, MacDoc shows only the ones you allowed." : "This version of macOS doesn't tell other apps which ones you allowed; System Settings shows that.") Remove an app's access and it has to ask you again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if access.apps.isEmpty {
                Text(access.certain ? "No app has access." : "No app asks for the camera or microphone.").foregroundStyle(.secondary)
            }
            VStack(spacing: 6) { ForEach(access.apps) { row($0, certain: access.certain).transition(.listRow) } }.rowsStayInside()
        }
    }

    func row(_ app: CaptureApp, certain: Bool) -> some View {
        let gone = certain ? [] : removed[app.id] ?? []
        return HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().aspectRatio(contentMode: .fit).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(captureText(app.kinds).capitalizedFirst).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !gone.isEmpty { Pill(text: gone == app.kinds ? "Access removed" : "\(captureText(gone).capitalizedFirst) removed", symbol: "checkmark", tint: .green) }
            if app.bundleID == nil {
                Button("Open Settings") { app.kinds.first?.openSettings() }
                    .help("Only System Settings can change this for a command-line program").accessibilityLabel("Open System Settings for \(app.name)")
            } else if gone != app.kinds {
                Button("Remove access…") { removing = app }.accessibilityLabel("Remove access for \(app.name)")
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 14)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Which of the two to remove, and whether to quit the app: an open one can keep what it has.
struct RemoveAccessSheet: View {
    let app: CaptureApp
    @ObservedObject var model: Model
    let onRemoved: (Set<CaptureKind>) -> Void
    @Environment(\.dismiss) private var dismiss
    enum Phase: Equatable { case choose, working, done(removed: Set<CaptureKind>, failed: Set<CaptureKind>, stillOpen: Bool) }
    @State private var phase = Phase.choose
    @State private var chosen: Set<CaptureKind>
    @State private var running = false
    @State private var quit = true

    init(app: CaptureApp, model: Model, onRemoved: @escaping (Set<CaptureKind>) -> Void) {
        self.app = app
        self.model = model
        self.onRemoved = onRemoved
        _chosen = State(initialValue: app.kinds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Remove access for \(app.name)?").font(.title3.bold()).lineLimit(2)
                    Text("It has to ask you again before it can use them. Nothing else in the app changes.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            switch phase {
            case .choose: choices
            case .working:
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Removing access…").foregroundStyle(.secondary) }
            case .done(let gone, let failed, let stillOpen): result(gone, failed, stillOpen)
            }
            HStack {
                Spacer()
                switch phase {
                case .choose:
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Remove access") { remove() }
                        .buttonStyle(PrimaryButtonStyle(colors: [.orange, .red])).disabled(chosen.isEmpty)
                case .working: EmptyView()
                case .done: Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(Backdrop())
        .interactiveDismissDisabled(phase == .working)
        .onAppear { running = !runningCopies(of: app.path).isEmpty }
    }

    var choices: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(CaptureKind.allCases.filter(app.kinds.contains), id: \.self) { kind in
                Toggle(isOn: Binding(get: { chosen.contains(kind) }, set: { on in
                    if on { chosen.insert(kind) } else { chosen.remove(kind) }
                })) { HStack(spacing: 6) { Image(systemName: kind.symbol).frame(width: 22); Text(kind.rawValue) } }
            }
            if running {
                Divider()
                Toggle(isOn: $quit) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quit \(app.name) too")
                        Text("While it's open it may keep the access it has. It can still ask you to save.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .toggleStyle(.checkbox)
    }

    @ViewBuilder func result(_ gone: Set<CaptureKind>, _ failed: Set<CaptureKind>, _ stillOpen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !gone.isEmpty {
                Label("Removed: \(captureText(gone))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text("To keep it blocked, choose Don't Allow the next time \(app.name) asks.").font(.callout).foregroundStyle(.secondary)
            }
            if !failed.isEmpty {
                Label("macOS didn't remove: \(captureText(failed)). Switch it off in System Settings instead.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Open Settings") { failed.first?.openSettings() }
            }
            if stillOpen && !gone.isEmpty {
                Label("\(app.name) is still open. Quit it to be sure it stops.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func remove() {
        guard let bundleID = app.bundleID else { return }
        let kinds = chosen, quitting = running && quit
        phase = .working
        Task {
            // Quit first: an open app could ask again the moment its access goes.
            if quitting { _ = await quitApp(at: app.path) }
            let failed = await Task.detached { removeAccess(kinds, bundleID: bundleID) }.value
            let gone = kinds.subtracting(failed)
            if !gone.isEmpty { model.log("Removed \(captureText(gone)) access for \(app.name)"); onRemoved(gone) }
            if !failed.isEmpty { model.log("Couldn't remove \(captureText(failed)) access for \(app.name)") }
            phase = .done(removed: gone, failed: failed, stillOpen: !runningCopies(of: app.path).isEmpty)
        }
    }
}
