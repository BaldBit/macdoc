// Installed apps and what they leave behind in the Library folders.
// Everything here goes to the Trash, never straight to deletion.

import AppKit
import Darwin
import Foundation

struct InstalledApp: Identifiable, Equatable {
    let path: String
    let name: String
    let bundleID: String
    /// Every name the app goes by (Finder's name, its bundle name, its program), lowercased.
    let names: Set<String>
    /// Identifiers of the helpers and extensions inside the app, lowercased.
    let helperIDs: Set<String>
    var bytes: Int64?
    var lastUsed: Date?
    /// When it was put in its folder.
    var added: Date?
    /// When its own settings or saved windows last changed, which mostly happens while it's open.
    var settingsChanged: Date?
    var id: String { path }
}

struct Leftover: Identifiable, Equatable {
    enum Match { case exact, name }
    let path: String
    var bytes: Int64
    /// `exact`: carries the app's own identifier. `name`: only the name is the same, so check it first.
    let match: Match
    /// Outside the home folder: only an administrator can remove it, so it's shown but not offered.
    let needsAdmin: Bool
    var id: String { path }
}

/// Leftovers in the Library folders whose app is no longer on this Mac.
struct Orphan: Identifiable, Equatable {
    let id: String
    var files: [Leftover]
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
}

// MARK: - Where apps keep things

/// Folders where each entry belongs to one app. Only entries directly inside these
/// (or one level deeper, in a maker's folder such as Google) are ever offered.
struct LibraryPlaces {
    var user = "\(home)/Library"
    var system = "/Library"

    var userFolders: [String] {
        ["Application Support", "Caches", "Preferences", "Preferences/ByHost", "HTTPStorages", "Saved Application State",
         "WebKit", "Logs", "Cookies", "Containers", "Group Containers", "Application Scripts", "LaunchAgents"].map { "\(user)/\($0)" }
    }
    var systemFolders: [String] {
        ["Application Support", "Caches", "Preferences", "Logs", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"].map { "\(system)/\($0)" }
    }
    /// The folders whose entries are named after the app rather than its identifier.
    var namedFolders: [String] { ["Application Support", "Caches", "Logs"].map { "\(user)/\($0)" } }

    /// The last check before anything moves to the Trash.
    func mayRemove(_ path: String) -> Bool {
        guard path == (path as NSString).standardizingPath, !userFolders.contains(path) else { return false }
        let parent = (path as NSString).deletingLastPathComponent
        return userFolders.contains(parent) || namedFolders.contains((parent as NSString).deletingLastPathComponent)
    }
}

private func contents(_ folder: String) -> [String] {
    guard !isProtected(folder) else { return [] }
    return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
}

// MARK: - Matching by identifier

/// The identifier in a file or folder name, lowercased: "ABCDE12345.group.com.maker.app.plist" -> "com.maker.app".
func identifier(in name: String) -> String {
    var id = name.lowercased()
    for ending in [".plist", ".savedstate", ".binarycookies"] where id.hasSuffix(ending) { id.removeLast(ending.count) }
    if let r = name.range(of: #"^[A-Z0-9]{10}\."#, options: .regularExpression) { id = String(id.dropFirst(name[r].count)) }
    if id.hasPrefix("group.") { id.removeFirst(6) }
    return id
}

/// Whether `id` is `owner` or something of its own ("com.maker.app.helper"). An owner needs three
/// parts for that, so a vague one ("com.maker") can't claim everything its maker sells.
func belongs(_ id: String, to owner: String) -> Bool {
    let parts = owner.split(separator: ".").count
    return (parts >= 2 && id == owner) || (parts >= 3 && id.hasPrefix(owner + "."))
}

/// "com.maker" of "com.maker.app".
private func maker(_ id: String) -> String { id.split(separator: ".").prefix(2).joined(separator: ".") }

/// Identifiers that are safely this app's: its own, and its helpers' when they share the maker
/// and no other installed app carries the same helper.
func ownIDs(of app: InstalledApp, among apps: [InstalledApp]) -> Set<String> {
    let main = app.bundleID.lowercased()
    let others = apps.filter { $0.path != app.path }
    // A second copy of the app still needs the data.
    if others.contains(where: { $0.bundleID.lowercased() == main }) { return [] }
    return Set([main]).union(app.helperIDs.filter { helper in
        maker(helper) == maker(main) && !others.contains { $0.bundleID.lowercased() == helper || $0.helperIDs.contains(helper) }
    })
}

func leftovers(of app: InstalledApp, among apps: [InstalledApp], places: LibraryPlaces = LibraryPlaces()) -> [Leftover] {
    let ids = ownIDs(of: app, among: apps)
    guard !ids.isEmpty else { return [] }
    let others = apps.filter { $0.path != app.path }
    let otherIDs = Set(others.flatMap { [$0.bundleID.lowercased()] + $0.helperIDs })
    let vague: Set<String> = ["electron", "app", "launcher", "helper", "updater", "agent", "installer", "applet"]
    let otherNames = Set(others.flatMap(\.names))
    let names = app.names.filter { $0.count >= 3 && !vague.contains($0) && !otherNames.contains($0) }

    /// The longest identifier that fits wins, so "com.maker.app.pro" isn't taken for "com.maker.app".
    func isOurs(_ entry: String) -> Bool {
        let id = identifier(in: entry)
        guard let best = ids.filter({ belongs(id, to: $0) }).map(\.count).max() else { return false }
        return !otherIDs.contains { $0.count > best && belongs(id, to: $0) }
    }

    var found: [Leftover] = []
    func add(_ path: String, _ match: Leftover.Match, admin: Bool = false) {
        guard exists(path), !found.contains(where: { $0.path == path }) else { return }
        found.append(Leftover(path: path, bytes: 0, match: match, needsAdmin: admin))
    }
    for folder in places.userFolders { for entry in contents(folder) where isOurs(entry) { add("\(folder)/\(entry)", .exact) } }
    for folder in places.systemFolders { for entry in contents(folder) where isOurs(entry) { add("\(folder)/\(entry)", .exact, admin: true) } }
    let makerName = app.bundleID.split(separator: ".").dropFirst().first.map { $0.lowercased() } ?? ""
    for folder in places.namedFolders {
        for entry in contents(folder) {
            let lower = entry.lowercased()
            if names.contains(lower) { add("\(folder)/\(entry)", .name) }
            // A maker's folder: Google/Chrome is "Google Chrome".
            if lower == makerName {
                for child in contents("\(folder)/\(entry)")
                where names.contains("\(lower) \(child.lowercased())") || names.contains(child.lowercased()) {
                    add("\(folder)/\(entry)/\(child)", .name)
                }
            }
        }
    }
    return measured(found)
}

private func measured(_ list: [Leftover]) -> [Leftover] {
    let sizes = Dictionary(sizesOf(list.map(\.path)).map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
    return list.map { var l = $0; l.bytes = sizes[l.path] ?? 0; return l }.sorted { $0.bytes > $1.bytes }
}

// MARK: - Leftovers of apps that are gone

/// Careful on purpose: only full identifiers count, and anything from a maker with an app still
/// installed is left out, since apps from one maker share files.
func orphans(among apps: [InstalledApp], places: LibraryPlaces = LibraryPlaces(),
             isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) -> [Orphan] {
    // macOS (Shortcuts goes by is.workflow) and building blocks many apps carry inside them.
    let shared: Set<String> = ["com.apple", "is.workflow", "org.sparkle-project", "com.juce"]
    let makers = Set(apps.flatMap { [maker($0.bundleID.lowercased())] + $0.helperIDs.map(maker) }).union(shared)
    var found: [String: [Leftover]] = [:]
    for folder in places.userFolders where !folder.hasSuffix("/Group Containers") {
        for entry in contents(folder) where !entry.contains("group.") {
            let id = identifier(in: entry)
            guard id.range(of: #"^[a-z]{2,4}(\.[a-z0-9_-]+){2,}$"#, options: .regularExpression) != nil,
                  !makers.contains(maker(id)), !isInstalled(id) else { continue }
            let key = id.split(separator: ".").prefix(3).joined(separator: ".")
            guard !isInstalled(key), exists("\(folder)/\(entry)") else { continue }
            found[key, default: []].append(Leftover(path: "\(folder)/\(entry)", bytes: 0, match: .exact, needsAdmin: false))
        }
    }
    return found.map { Orphan(id: $0.key, files: measured($0.value)) }.sorted { $0.bytes > $1.bytes }
}

// MARK: - Reading the installed apps

private func infoPlist(_ bundle: String) -> [String: Any] {
    for file in ["Contents/Info.plist", "Info.plist"] {
        if let info = NSDictionary(contentsOfFile: "\(bundle)/\(file)") as? [String: Any] { return info }
    }
    return [:]
}

private func helperIDs(in app: String) -> Set<String> {
    var ids: Set<String> = []
    for folder in ["PlugIns", "Extensions", "XPCServices", "Library/LoginItems", "Library/SystemExtensions", "Helpers", "Applications", "Frameworks"] {
        for entry in contents("\(app)/Contents/\(folder)")
        where ["app", "appex", "xpc", "systemextension"].contains((entry as NSString).pathExtension) {
            if let id = infoPlist("\(app)/Contents/\(folder)/\(entry)")["CFBundleIdentifier"] as? String { ids.insert(id.lowercased()) }
        }
    }
    return ids
}

private func settingsChanged(_ id: String, places: LibraryPlaces = LibraryPlaces()) -> Date? {
    ["Preferences/\(id).plist", "Saved Application State/\(id).savedState", "HTTPStorages/\(id)", "Caches/\(id)",
     "Containers/\(id)/Data/Library/Preferences/\(id).plist"].map { "\(places.user)/\($0)" }.filter(exists)
        .compactMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }.max()
}

func readApp(_ path: String) -> InstalledApp? {
    let info = infoPlist(path)
    guard let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
    func bare(_ s: String) -> String { s.hasSuffix(".app") ? String(s.dropLast(4)) : s }
    let shown = bare(FileManager.default.displayName(atPath: path))
    let names = [shown, bare((path as NSString).lastPathComponent)]
        + ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"].compactMap { info[$0] as? String }
    let item = MDItemCreate(nil, path as CFString)
    return InstalledApp(path: path, name: shown, bundleID: id, names: Set(names.map { $0.lowercased() }), helperIDs: helperIDs(in: path),
                        lastUsed: item.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) } as? Date, added: dateAdded(path), settingsChanged: settingsChanged(id))
}

/// Apps in the Applications folders, including those one folder down.
func installedApps(in roots: [String] = ["/Applications", "\(home)/Applications"]) -> [InstalledApp] {
    var paths: [String] = []
    for root in roots {
        for entry in contents(root) {
            if entry.hasSuffix(".app") { paths.append("\(root)/\(entry)") }
            else { paths += contents("\(root)/\(entry)").filter { $0.hasSuffix(".app") }.map { "\(root)/\(entry)/\($0)" } }
        }
    }
    return paths.compactMap(readApp).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// macOS's own apps can't be removed, and MacDoc doesn't remove itself.
func canUninstall(_ app: InstalledApp) -> Bool {
    if app.bundleID == Bundle.main.bundleIdentifier || app.bundleID == "local.diskhelper" { return false }
    if (app.path as NSString).resolvingSymlinksInPath.hasPrefix("/System/") { return false }
    var info = stat()
    return lstat(app.path, &info) == 0 && info.st_flags & UInt32(SF_RESTRICTED) == 0
}

// MARK: - Apps you may not need

let unusedAfterDays = 90.0

/// What this Mac runs without you opening it: programs running now, background helpers that
/// are switched on, and the developer tools in use.
func backgroundUse() -> (programs: [String], labels: [String]) {
    let helpers = startupItems().filter(\.enabled)
    let running = sh("ps -axo comm=").out.split(separator: "\n").map(String.init)
    let tools = hasDeveloperTools() ? [sh("xcode-select -p").out.trimmingCharacters(in: .whitespacesAndNewlines)] : []
    return (running + helpers.map(\.program) + tools, helpers.map { $0.label.lowercased() })
}

/// Apps with no sign of use for `unusedAfterDays`. macOS often has no record of when an app was
/// last opened, so its settings and the day it was added must be that old too.
func unusedApps(_ apps: [InstalledApp], programs: [String], labels: [String], now: Date = Date()) -> [InstalledApp] {
    apps.filter { app in
        guard let seen = [app.lastUsed, app.settingsChanged, app.added].compactMap({ $0 }).max(),
              now.timeIntervalSince(seen) >= unusedAfterDays * 86400 else { return false }
        let id = app.bundleID.lowercased()
        return !programs.contains { $0.hasPrefix(app.path + "/") } && !labels.contains { $0 == id || $0.hasPrefix(id + ".") }
    }
}

// MARK: - Removing

/// Moves an app to the Trash. Apps installed by the App Store or an installer belong to the
/// system, so Finder does those: it asks for an administrator when it needs one.
func trashApp(_ path: String) -> String? {
    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil); return nil } catch {
        let target = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let r = sh("osascript -e \(q("tell application \"Finder\" to delete (POSIX file \"\(target)\" as alias)"))")
        return FileManager.default.fileExists(atPath: path) ? (r.out.isEmpty ? error.localizedDescription : r.out) : nil
    }
}

/// Whether any program inside the app is running.
func isRunning(_ app: InstalledApp) -> Bool {
    NSWorkspace.shared.runningApplications.contains { $0.bundleURL.map { $0.path == app.path || $0.path.hasPrefix(app.path + "/") } == true }
}

/// Uninstalls one of several apps, taking what the uninstaller ticks by itself: the app and the files
/// carrying its identifier. Returns what went, or why the app or some of its files stayed.
func uninstall(_ app: InstalledApp, bytes: Int64, among all: [InstalledApp]) -> (gone: Bool, bytes: Int64, problem: String?) {
    if isRunning(app) { return (false, 0, "it's open") }
    let files = leftovers(of: app, among: all).filter { $0.match == .exact && !$0.needsAdmin }
    // The app goes first: if it can't go, its files must stay.
    if let problem = trashApp(app.path) { return (false, 0, problem) }
    let failed = trashLeftovers(files)
    return (true, bytes + files.filter { !failed.contains($0) }.reduce(0) { $0 + $1.bytes },
            failed.isEmpty ? nil : "the app went, but these stayed: " + failed.map { short($0.path) }.joined(separator: ", "))
}

/// Moves leftovers to the Trash and returns the ones that couldn't be moved.
func trashLeftovers(_ files: [Leftover], places: LibraryPlaces = LibraryPlaces()) -> [Leftover] {
    files.filter { file in
        guard !file.needsAdmin, places.mayRemove(file.path) else { return true }
        // Stop a background helper before its file goes, or it stays loaded until you log out.
        if file.path.hasPrefix("\(places.user)/LaunchAgents/") { sh("launchctl bootout gui/\(getuid()) \(q(file.path))") }
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: file.path), resultingItemURL: nil); return false } catch { return true }
    }
}
