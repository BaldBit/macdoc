// The Installed and Startup parts of the Apps & Memory tab: uninstall apps with
// everything they leave behind, and switch off what starts by itself.

import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppsModel: ObservableObject {
    @Published var apps: [InstalledApp] = []
    @Published var gone: [Orphan] = []
    @Published var startup: [StartupItem] = []
    @Published var loading = false
    @Published var loaded = false
    @Published var switching: Set<String> = []
    @Published var trouble: String?
    /// The sizes the list is sorted by. They lag behind the ones shown, so no row moves under a click.
    @Published private var ranked: [String: Int64] = [:]
    var pointerOnList = false { didSet { settle() } }

    /// The apps A to Z, or largest first. Until sizes are in for the first time, both are A to Z.
    func sorted(bySize: Bool) -> [InstalledApp] {
        guard bySize else { return apps }
        return apps.enumerated().sorted { a, b in
            let (x, y) = (ranked[a.element.path] ?? -1, ranked[b.element.path] ?? -1)
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }

    /// Sorts by the new sizes once they are all in and the pointer is off the list.
    func settle() {
        guard !loading, !pointerOnList else { return }
        let sizes = Dictionary(apps.compactMap { a in a.bytes.map { (a.path, $0) } }, uniquingKeysWith: { a, _ in a })
        if sizes != ranked { ranked = sizes }
    }

    func load() {
        guard !loading else { return }
        loading = true
        Task.detached {
            let all = installedApps()
            let old = await MainActor.run { () -> [String: Int64] in
                let sizes = Dictionary(self.apps.compactMap { a in a.bytes.map { (a.path, $0) } }, uniquingKeysWith: { a, _ in a })
                self.apps = all.map { var a = $0; a.bytes = sizes[a.path]; return a }
                self.loaded = true
                return sizes
            }
            let gone = orphans(among: all)
            await MainActor.run { self.gone = gone }
            // Sizes arrive a few at a time; one slow app (Xcode) doesn't hold up the rest.
            let paths = all.map(\.path).filter { old[$0] == nil }
            await inParallel(paths, limit: 3, { sizeOf([$0]) }) { path, bytes in
                await MainActor.run { if let i = self.apps.firstIndex(where: { $0.path == path }) { self.apps[i].bytes = bytes } }
            }
            await MainActor.run { self.loading = false; self.settle() }
        }
    }

    func loadStartup() {
        Task.detached {
            let items = startupItems()
            await MainActor.run { self.startup = items }
        }
    }

    func toggle(_ item: StartupItem, log: @escaping (String) -> Void) {
        guard !switching.contains(item.id) else { return }
        switching.insert(item.id)
        trouble = nil
        let on = !item.enabled
        Task.detached {
            let problem = setStartup(item, on: on)
            let items = startupItems()
            await MainActor.run {
                self.switching.remove(item.id)
                self.startup = items
                if let problem { self.trouble = "\(item.name): \(problem)" }
                log("Startup item \(item.label) switched \(on ? "on" : "off")\(problem.map { ": \($0)" } ?? "")")
            }
        }
    }
}

// MARK: - The tab

struct AppsTab: View {
    enum Part: String, CaseIterable { case running = "Running", installed = "Installed", startup = "Startup", privacy = "Camera & Mic" }
    @ObservedObject var monitor: ProcessMonitor
    @ObservedObject var model: Model
    @StateObject private var library = AppsModel()
    @State private var part: Part

    init(monitor: ProcessMonitor, model: Model, part: Part = .running) {
        self.monitor = monitor
        self.model = model
        _part = State(initialValue: part)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 440).padding(.top, 14)
            switch part {
            case .running: ProcessesView(monitor: monitor, swapGB: model.swapGB)
            case .installed: InstalledView(library: library, model: model)
            case .startup: StartupView(library: library, model: model)
            case .privacy: PrivacyView(model: model)
            }
        }
    }
}

// MARK: - Installed

/// What the removal sheet is about: an app with its leftovers, or leftovers alone.
enum Removal: Identifiable {
    case app(InstalledApp), gone(Orphan)
    var id: String { switch self { case .app(let a): a.path; case .gone(let o): o.id } }
}

struct InstalledView: View {
    @ObservedObject var library: AppsModel
    @ObservedObject var model: Model
    @State private var search = ""
    @State private var bySize = true
    @State private var removal: Removal?

    var shown: [InstalledApp] {
        library.sorted(bySize: bySize).filter { canUninstall($0) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !model.hasFullDiskAccess { FullDiskAccessCard(model: model) }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Installed apps").font(.title3.bold())
                            Text("Uninstall one together with the caches, settings and helpers it would leave behind.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if library.loading { ProgressView().controlSize(.small) }
                        TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 150)
                        SortMenu(selection: $bySize, options: [(true, "Size", "largest first"), (false, "Name", "A to Z")])
                    }
                    LazyVStack(spacing: 6) {
                        ForEach(shown) { app in InstalledRow(app: app) { removal = .app(app) } }
                    }
                    .contentShape(Rectangle())   // the gaps between rows count too
                    .onHover { library.pointerOnList = $0 }
                    .onDisappear { library.pointerOnList = false }
                    if library.loaded && shown.isEmpty {
                        Text(search.isEmpty ? "No apps found." : "No app matches “\(search)”.").foregroundStyle(.secondary)
                    }
                }
                if !library.gone.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Left behind by apps that are gone").font(.title3.bold())
                            Text("MacDoc found no installed app for these. A command-line tool may still use them, so look before removing.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        LazyVStack(spacing: 6) {
                            ForEach(library.gone) { orphan in
                                ListRow(icon: Image(systemName: "questionmark.folder.fill"), title: orphan.id,
                                        subtitle: "\(orphan.files.count) item\(orphan.files.count == 1 ? "" : "s")",
                                        value: formatBytes(orphan.bytes), action: "Review") { removal = .gone(orphan) }
                            }
                        }
                    }
                }
            }
            .padding(24)
        }.themedScroll()
        .onAppear { library.load() }
        .sheet(item: $removal) { RemovalSheet(removal: $0, model: model) { library.load() } }
    }
}

struct InstalledRow: View {
    let app: InstalledApp
    let onRemove: () -> Void

    var body: some View {
        ListRow(icon: Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)), title: app.name,
                subtitle: app.lastUsed.map { "Last opened \($0.formatted(.relative(presentation: .named)))" } ?? "Not opened recently, as far as macOS knows",
                value: app.bytes.map(formatBytes) ?? "…", action: "Uninstall", onAction: onRemove)
    }
}

/// A row with an icon, two lines, a figure and one button.
struct ListRow: View {
    let icon: Image
    let title: String
    let subtitle: String
    let value: String
    let action: String
    let onAction: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            icon.resizable().aspectRatio(contentMode: .fit).frame(width: 32, height: 32).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(value).font(.subheadline.bold()).monospacedDigit()
            Button(action, action: onAction).accessibilityLabel("\(action) \(title)")
        }
        .padding(.vertical, 9).padding(.horizontal, 14)
        .background(.white.opacity(hovering ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering = $0 }
    }
}

// MARK: - Removing

/// Lists everything that would go, with the safe matches ticked. Nothing moves until the button is pressed.
struct RemovalSheet: View {
    let removal: Removal
    @ObservedObject var model: Model
    let onRemoved: () -> Void
    @Environment(\.dismiss) private var dismiss
    enum Phase: Equatable { case looking, choose, working(String), done(Int64, failed: [String]), stopped(String) }
    @State private var phase = Phase.looking
    @State private var files: [Leftover] = []
    @State private var chosen: Set<String> = []
    @State private var sharedCopy = false
    @State private var appBytes: Int64 = 0

    var app: InstalledApp? { if case .app(let a) = removal { a } else { nil } }
    var name: String { switch removal { case .app(let a): a.name; case .gone(let o): o.id } }
    var picked: [Leftover] { files.filter { chosen.contains($0.path) && !$0.needsAdmin } }
    var total: Int64 { appBytes + picked.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if let app { Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 48, height: 48) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(app == nil ? "Remove what \(name) left behind?" : "Uninstall \(name)?").font(.title3.bold()).lineLimit(2)
                    Text("It all goes to the Trash, so you can put it back until you empty it.").font(.callout).foregroundStyle(.secondary)
                }
            }
            switch phase {
            case .looking: working("Looking for its files…")
            case .working(let what): working(what)
            case .choose: chooser
            case .done(let bytes, let failed): result(bytes, failed)
            case .stopped(let why):
                Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                switch phase {
                case .looking, .choose:
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Move to Trash (\(formatBytes(total)))") { remove() }
                        .buttonStyle(PrimaryButtonStyle(colors: [.orange, .red]))
                        .disabled(phase == .looking || (app == nil && picked.isEmpty))
                case .working: EmptyView()
                default: Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(Backdrop())
        .interactiveDismissDisabled({ if case .working = phase { true } else { false } }())
        .task { await look() }
    }

    func working(_ text: String) -> some View {
        HStack(spacing: 10) { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
    }

    var chooser: some View {
        let sure = files.filter { $0.match == .exact && !$0.needsAdmin }
        let maybe = files.filter { $0.match == .name && !$0.needsAdmin }
        let admin = files.filter(\.needsAdmin)
        return VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let app { group("The app", "") { line(app.path, appBytes) { Image(systemName: "checkmark.square.fill").foregroundStyle(.secondary) } } }
                    if !sure.isEmpty {
                        group(app == nil ? "Files" : "Its own files",
                              app == nil ? "Tick what you want to remove." : "These carry the app's own identifier. Settings and saved data go too.") { rows(sure) }
                    }
                    if !maybe.isEmpty { group("Check first", "Only the name matches, and these can hold your own data. Tick them if you're sure.") { rows(maybe) } }
                    if !admin.isEmpty {
                        group("Needs an administrator", "Outside your home folder, so MacDoc leaves these. You can remove them in Finder.") {
                            ForEach(admin) { file in line(file.path, file.bytes) { Image(systemName: "lock.fill").foregroundStyle(.secondary) } }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 340)
            if sharedCopy { note("Another copy of \(name) is on this Mac, so its data stays.") }
            if !model.hasFullDiskAccess { note("Without Full Disk Access MacDoc can't look in every folder, so some files may be missing here.") }
        }
    }

    func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    func group<Content: View>(_ title: String, _ explain: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if !explain.isEmpty { Text(explain).font(.callout).foregroundStyle(.secondary) }
            content()
        }
    }

    func rows(_ list: [Leftover]) -> some View {
        ForEach(list) { file in
            line(file.path, file.bytes) {
                Toggle("Remove \(short(file.path))", isOn: Binding(get: { chosen.contains(file.path) }, set: { on in
                    if on { chosen.insert(file.path) } else { chosen.remove(file.path) }
                })).toggleStyle(.checkbox).labelsHidden()
            }
        }
    }

    func line<Lead: View>(_ path: String, _ bytes: Int64, @ViewBuilder lead: () -> Lead) -> some View {
        HStack(spacing: 8) {
            lead().frame(width: 18)
            Text(short(path)).font(.callout).lineLimit(1).truncationMode(.middle).help(path)
            Spacer()
            Text(formatBytes(bytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.bordered).controlSize(.small).help("Show in Finder").accessibilityLabel("Show \(short(path)) in Finder")
        }
    }

    func result(_ bytes: Int64, _ failed: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Moved \(formatBytes(bytes)) to the Trash", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            HStack {
                Text("The space is free once the Trash is emptied.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                // MacDoc can only empty the Trash itself with Full Disk Access.
                if model.hasFullDiskAccess { Button("Empty Trash…") { model.confirmEmptyTrash() } }
                else { Button("Open Trash") { NSWorkspace.shared.open(URL(fileURLWithPath: "\(home)/.Trash")) } }
            }
            if !failed.isEmpty {
                Text("macOS wouldn't let MacDoc move these:").font(.callout)
                ForEach(failed, id: \.self) { path in line(path, 0) { Image(systemName: "lock.fill").foregroundStyle(.secondary) } }
            }
        }
    }

    func look() async {
        guard phase == .looking else { return }
        switch removal {
        case .gone(let orphan): files = orphan.files   // nothing ticked: it's a guess that the app is gone
        case .app(let app):
            // Read now: what's another app's is only known from every app on this Mac.
            let all = await Task.detached { installedApps() }.value
            sharedCopy = all.contains { $0.path != app.path && $0.bundleID.lowercased() == app.bundleID.lowercased() }
            (files, appBytes) = await Task.detached { (leftovers(of: app, among: all), app.bytes ?? sizeOf([app.path])) }.value
            chosen = Set(files.filter { $0.match == .exact && !$0.needsAdmin }.map(\.path))
        }
        phase = .choose
    }

    func remove() {
        let list = picked, app = self.app, name = self.name
        Task {
            var bytes: Int64 = 0
            if let app {
                phase = .working("Quitting \(name)…")
                guard await quitApp(at: app.path) else {
                    phase = .stopped("\(name) is still open. Quit it, then try again. Nothing was removed.")
                    return
                }
                phase = .working("Moving \(name) to the Trash…")
                // The app goes first: if it can't go, its files must stay.
                if let problem = await Task.detached(operation: { trashApp(app.path) }).value {
                    phase = .stopped("macOS wouldn't let MacDoc remove \(name), so its files were left alone. \(problem)")
                    model.log("Couldn't uninstall \(name): \(problem)")
                    return
                }
                bytes += appBytes
            }
            // Also when some files stay behind: the app itself has moved.
            defer { model.diskChangedAt = Date() }
            phase = .working("Moving its files to the Trash…")
            let failed = await Task.detached { trashLeftovers(list) }.value
            bytes += list.filter { !failed.contains($0) }.reduce(0) { $0 + $1.bytes }
            model.log("\(app == nil ? "Removed leftovers of" : "Uninstalled") \(name): \(formatBytes(bytes)) moved to the Trash\(failed.isEmpty ? "" : ", \(failed.count) couldn't be moved")")
            phase = .done(bytes, failed: failed.map(\.path))
            onRemoved()
        }
    }
}

/// The programs running from inside an app, itself included.
func runningCopies(of path: String) -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.bundleURL.map { $0.path == path || $0.path.hasPrefix(path + "/") } ?? false }
}

/// Asks the app to quit, as if you did it yourself, and waits while it may ask you to save.
func quitApp(at path: String) async -> Bool {
    runningCopies(of: path).forEach { $0.terminate() }
    for _ in 0..<60 where !runningCopies(of: path).isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
    return runningCopies(of: path).isEmpty
}

// MARK: - Startup

struct StartupView: View {
    @ObservedObject var library: AppsModel
    @ObservedObject var model: Model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    Image(systemName: "power.circle.fill").font(.system(size: 28)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Apps that open at login").font(.headline)
                        Text("macOS keeps this list to itself, along with some newer background items. Change them in System Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
                .panel()
                if let trouble = library.trouble {
                    Label(trouble, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                section("Background helpers", "Small programs apps start for themselves. Switching one off is safe to try: the app still opens, but may stop updating or syncing in the background.",
                        library.startup.filter { !$0.isDaemon })
                section("For the whole Mac", "These run for every user, so only an administrator can change them.", library.startup.filter(\.isDaemon))
            }
            .padding(24)
        }.themedScroll()
        .onAppear { library.loadStartup() }
    }

    @ViewBuilder func section(_ title: String, _ explain: String, _ items: [StartupItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.bold())
                    Text(explain).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 6) { ForEach(items) { row($0) } }
            }
        }
    }

    func row(_ item: StartupItem) -> some View {
        HStack(spacing: 14) {
            Group {
                if let app = item.appPath, !item.missing { Image(nsImage: NSWorkspace.shared.icon(forFile: app)).resizable() }
                else { Image(systemName: "gearshape.2.fill").resizable().foregroundStyle(.secondary) }
            }
            .aspectRatio(contentMode: .fit).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline).lineLimit(1)
                Text(item.name == item.label ? item.runs : "\(item.runs) · \(item.label)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if item.missing { Text("Its program is gone, so this does nothing").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if item.running { Pill(text: "Running", symbol: "circle.fill", tint: .green) }
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
            if item.isDaemon {
                Image(systemName: "lock.fill").foregroundStyle(.tertiary).frame(width: 38).help("Only an administrator can change this")
            } else {
                Toggle(item.name, isOn: Binding(get: { item.enabled }, set: { _ in library.toggle(item, log: model.log) }))
                    .toggleStyle(.macSwitch).labelsHidden().disabled(library.switching.contains(item.id))
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 14)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
