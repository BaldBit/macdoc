// The things MacDoc can clean, and the places it only points you to.

import AppKit
import Foundation
import SwiftUI

let dockerData = "\(home)/Library/Containers/com.docker.docker"
let dockerInstaller = "\(home)/Library/Application Support/com.docker.install"
let uvCache = "\(home)/.cache/uv"
let npmCache = "\(home)/.npm/_cacache"
let userCaches = "\(home)/Library/Caches"
let userLogs = "\(home)/Library/Logs"
let pubCache = "\(home)/.pub-cache"
let javaDownloads = ["\(home)/.m2/repository", "\(home)/.gradle/caches"]
let xcodeData = ["\(home)/Library/Developer/Xcode/DerivedData",
                 "\(home)/Library/Developer/CoreSimulator/Caches"]
    + ["iOS", "watchOS", "tvOS", "macOS", "visionOS"].map { "\(home)/Library/Developer/Xcode/\($0) DeviceSupport" }
let xcodeArchives = "\(home)/Library/Developer/Xcode/Archives"
let deviceBackups = "\(home)/Library/Application Support/MobileSync/Backup"
let oldLogDays = 14

// MARK: - Measuring helpers

func pathMeasure(_ paths: [String]) -> Measurement {
    let files = paths.filter(exists).map { ReviewFile(path: $0, bytes: sizeOf([$0]), note: short(($0 as NSString).deletingLastPathComponent)) }
        .filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    return Measurement(bytes: files.reduce(0) { $0 + $1.bytes }, details: files.map { short($0.path) },
                       folders: Set(files.map(\.path)), files: files)
}

/// Size of each path, biggest first, from one `du` call.
func sizesOf(_ paths: [String]) -> [(path: String, bytes: Int64)] {
    guard !paths.isEmpty else { return [] }
    let asked = Set(paths)   // a line break in a name can make a line that isn't one of them
    return sh("du -sk " + paths.map(q).joined(separator: " ") + " 2>/dev/null").out
        .split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0]), asked.contains(String(parts[1])) else { return nil }
            return (String(parts[1]), kb * 1024)
        }
        .sorted { $0.bytes > $1.bytes }
}

func projectMeasure(_ projects: [Project], folders: [String], markers: [String], verb: String) -> Measurement {
    let files = projects.map { p in
        ReviewFile(path: p.path, bytes: sizeOf(folders.map { "\(p.path)/\($0)" }),
                   note: "\(verb.prefix(1).uppercased() + verb.dropFirst()) \(ago(p.idleDays(markers))) · \(short((p.path as NSString).deletingLastPathComponent))",
                   parts: folders)
    }.sorted { $0.bytes > $1.bytes }
    let details = files.map { "\(short($0.path)): \(formatBytes($0.bytes))" }
    let note = projects.isEmpty ? nil : "\(projects.count) project\(projects.count == 1 ? "" : "s")"
    return Measurement(bytes: files.reduce(0) { $0 + $1.bytes }, note: note, details: details, folders: Set(projects.map(\.path)), files: files)
}

// MARK: - App caches

/// Cache folders other apps keep in ~/Library/Caches. Skips macOS's own caches,
/// Homebrew (its own item) and anything belonging to an app that is open now,
/// so no running app loses files under its feet.
func appCacheFolders() -> [String] {
    let running = NSWorkspace.shared.runningApplications
    let ids = running.compactMap(\.bundleIdentifier)
    let names = Set(running.compactMap(\.localizedName))
    // Folders named after a company rather than the app's bundle id.
    let aliases = ["Google": "com.google.Chrome", "Firefox": "org.mozilla.firefox", "Mozilla": "org.mozilla.firefox",
                   "BraveSoftware": "com.brave.Browser", "Microsoft Edge": "com.microsoft.edgemac"]
    let entries = (try? FileManager.default.contentsOfDirectory(atPath: userCaches)) ?? []
    return entries.filter { name in
        if name.hasPrefix("com.apple.") || name.hasPrefix(".") || name == "Homebrew" || name == "pip" { return false }
        if names.contains(name) { return false }
        if ids.contains(where: { name == $0 || name.hasPrefix($0 + ".") }) { return false }
        if let id = aliases[name], ids.contains(where: { $0.hasPrefix(id) }) { return false }
        return true
    }
    .map { "\(userCaches)/\($0)" }
}

func appCachesMeasure() -> Measurement {
    let sized = sizesOf(appCacheFolders()).filter { $0.bytes > 0 }
    let total = sized.reduce(Int64(0)) { $0 + $1.bytes }
    let details = sized.prefix(8).map { "\(($0.path as NSString).lastPathComponent): \(formatBytes($0.bytes))" }
        + (sized.count > 8 ? ["and \(sized.count - 8) more"] : [])
    return Measurement(bytes: total, note: sized.isEmpty ? nil : "\(sized.count) apps · open apps are skipped", details: details,
                       folders: Set(sized.map(\.path)), files: sized.map { ReviewFile(path: $0.path, bytes: $0.bytes) })
}

// MARK: - Old logs

let oldLogsFind = "find \(q(userLogs)) -type f -mtime +\(oldLogDays) ! -name 'MacDoc.log'"

func oldLogsMeasure() -> Measurement {
    let kb = Int64(sh(oldLogsFind + " -exec du -sk {} + 2>/dev/null | awk '{s+=$1} END {print s+0}'").out) ?? 0
    return Measurement(bytes: kb * 1024, details: kb > 0 ? [short(userLogs) + " (files older than \(oldLogDays) days)"] : [])
}

// MARK: - Homebrew

func homebrewMeasure() -> Measurement {
    let dry = sh("brew cleanup -n --prune=all 2>/dev/null")
    guard dry.code == 0 else { return Measurement() }
    let lines = dry.out.split(separator: "\n").map(String.init)
    // "==> This operation would free approximately 213.8MB of disk space."
    let bytes = lines.last { $0.contains("approximately") }
        .flatMap { $0.components(separatedBy: "approximately ").last }
        .map(parseDockerSize) ?? 0
    let removed = lines.filter { $0.hasPrefix("Would remove") }
        .map { $0.replacingOccurrences(of: "Would remove: ", with: "").replacingOccurrences(of: home, with: "~") }
    return Measurement(bytes: bytes, note: removed.isEmpty ? nil : "\(removed.count) old files and versions",
                       details: Array(removed.prefix(6)) + (removed.count > 6 ? ["and \(removed.count - 6) more"] : []))
}

// MARK: - The cleanup list

let items: [Item] = [
    Item(id: "docker", title: "Docker images & build cache", symbol: "shippingbox.fill", tint: .blue,
         removes: "Stopped containers, images that no container uses, unused networks and the build cache. Volumes (your databases) are kept, and automatic cleaning keeps stopped containers too.",
         after: "Images download again the next time a project needs them. If Docker is off, it is started for the clean and quit again.",
         safety: .safe, auto: true,
         isHere: { exists(dockerApp) || hasTool("docker") },
         measure: dockerMeasure,
         clean: { dockerPrune(automatic: $0 == nil) }),
    Item(id: "appCaches", title: "App caches", symbol: "square.stack.3d.up.fill", tint: .orange,
         removes: "Files apps keep in ~/Library/Caches to start faster, such as browser caches and leftover update downloads. Caches of apps that are open now, and macOS's own, are left alone.",
         after: "Each app rebuilds what it needs, so it may open a little slower the first time.",
         safety: .safe, auto: true,
         measure: appCachesMeasure,
         clean: { reviewed in removeAll(appCacheFolders().filter { wasReviewed($0, reviewed) }) }),
    Item(id: "flutter", title: "Flutter build caches", symbol: "hammer.fill", tint: .teal,
         removes: "The build and .dart_tool folders of each Flutter project (the same as running flutter clean). Your code is not touched.",
         after: "The next build of that project takes a few minutes longer. Automatic cleaning only clears projects not built for 14 days.",
         safety: .slower, auto: true,
         isHere: { exists(pubCache) || hasTool("flutter") },
         measure: { projectMeasure(flutterTargets(minIdleDays: 0), folders: flutterCaches, markers: flutterMarkers, verb: "last built") },
         clean: { reviewed in
             let found = flutterTargets(minIdleDays: reviewed == nil ? flutterAutoIdleDays : 0, automatic: reviewed == nil)
             let targets = found.filter { wasReviewed($0.path, reviewed) }
             guard !targets.isEmpty else { return .skipped("No idle projects") }
             if case .failed(let e) = removeAll(targets.flatMap { p in flutterCaches.map { "\(p.path)/\($0)" } }) { return .failed(e) }
             return .done("Cleaned " + targets.map(\.name).joined(separator: ", "))
         }),
    Item(id: "xcode", title: "Xcode build data & device files", symbol: "hammer.circle.fill", tint: .indigo,
         removes: "DerivedData (Xcode's build files and indexes), Simulator caches, and the device support files Xcode copies from each iPhone you connect.",
         after: "Xcode rebuilds them: the next build is slower, and connecting a device for the first time again takes a few minutes.",
         safety: .slower, auto: true,
         isHere: { exists("/Applications/Xcode.app") || xcodeData.contains(where: exists) },
         measure: { pathMeasure(xcodeData) },
         clean: { reviewed in removeAll(xcodeData.filter { wasReviewed($0, reviewed) }) }),
    Item(id: "pnpm", title: "Unused pnpm packages", symbol: "cube.box.fill", tint: .yellow,
         removes: "Packages in pnpm's shared store that no project on this Mac uses any more.",
         after: "Projects keep working. A package downloads again if a project needs it later.",
         safety: .safe, auto: true,
         isHere: { hasTool("pnpm") },
         measure: {
             let store = sh("pnpm store path 2>/dev/null").out
             guard !store.isEmpty else { return Measurement() }
             return Measurement(bytes: sizeOf([store]), note: "store size; only unused packages go", details: [short(store)])
         },
         clean: { _ in command("pnpm store prune") }),
    Item(id: "homebrew", title: "Homebrew old versions", symbol: "mug.fill", tint: .brown,
         removes: "Old versions of tools Homebrew has replaced with newer ones, and its download cache.",
         after: "Your installed tools keep working; only the versions you no longer use go.",
         safety: .safe, auto: true,
         isHere: { hasTool("brew") },
         measure: homebrewMeasure,
         clean: { _ in command("brew cleanup --prune=all") }),
    Item(id: "uv", title: "uv Python cache", symbol: "shippingbox.and.arrow.backward.fill", tint: .purple,
         removes: "Python packages that uv downloaded and keeps for reuse.",
         after: "They download again when a Python project needs them.",
         safety: .safe, auto: true,
         isHere: { hasTool("uv") },
         measure: { pathMeasure([uvCache]) },
         clean: { _ in command("uv cache clean") }),
    Item(id: "npm", title: "npm cache", symbol: "n.square.fill", tint: .red,
         removes: "Packages npm downloaded and keeps for reuse.",
         after: "They download again the next time a project installs them.",
         safety: .safe, auto: true,
         isHere: { hasTool("npm") },
         measure: { pathMeasure([npmCache]) },
         clean: { _ in command("npm cache clean --force") }),
    Item(id: "dockerInstaller", title: "Docker installer leftovers", symbol: "archivebox.fill", tint: .cyan,
         removes: "Files Docker Desktop leaves behind after it updates itself.",
         after: "Nothing changes. Docker keeps working as before.",
         safety: .safe, auto: true,
         isHere: { exists(dockerInstaller) },
         measure: { pathMeasure([dockerInstaller]) },
         clean: { _ in removeAll([dockerInstaller]) }),
    Item(id: "logs", title: "Old app logs", symbol: "doc.text.fill", tint: .gray,
         removes: "Log files in ~/Library/Logs that haven't changed for \(oldLogDays) days.",
         after: "Nothing changes. Apps start new logs as they need them.",
         safety: .safe, auto: true,
         measure: oldLogsMeasure,
         clean: { _ in
             let r = sh(oldLogsFind + " -delete 2>&1")
             return r.code == 0 ? .done("Removed old logs") : .failed(r.out)
         }),
    Item(id: "simulator", title: "Broken iOS Simulator devices", symbol: "iphone.gen3.slash", tint: .pink,
         removes: "Simulated iPhones and iPads that no installed iOS version can run any more.",
         after: "Nothing you can use is lost: these devices can't start anyway.",
         safety: .safe, auto: true,
         isHere: { exists(simulatorFolder) },
         measure: {
             let devices = unavailableSimulatorDevices()
             return Measurement(bytes: sizeOf(devices.map(\.path)), details: devices.map(\.label))
         },
         clean: { _ in command("xcrun simctl delete unavailable") }),
    Item(id: "pub", title: "Dart & Flutter package downloads", symbol: "arrow.down.app.fill", tint: .mint,
         removes: "Every package in ~/.pub-cache that Flutter and Dart projects downloaded.",
         after: "Run flutter pub get in a project before building it; packages download again. Never cleaned automatically.",
         safety: .manual, auto: false,
         isHere: { exists(pubCache) },
         measure: { pathMeasure([pubCache]) },
         clean: { _ in removeAll([pubCache]) }),
    Item(id: "java", title: "Maven & Gradle downloads", symbol: "cup.and.saucer.fill", tint: .orange,
         removes: "Libraries Maven (~/.m2) and Gradle downloaded for Java and Android projects.",
         after: "The next build of a Java or Android project downloads them again, which can take a while. Never cleaned automatically.",
         safety: .manual, auto: false,
         isHere: { javaDownloads.contains(where: exists) },
         measure: { pathMeasure(javaDownloads) },
         clean: { reviewed in removeAll(javaDownloads.filter { wasReviewed($0, reviewed) }) }),
    Item(id: "node", title: "node_modules in idle projects", symbol: "folder.fill.badge.minus", tint: .red,
         removes: "The node_modules folder of every project untouched for 30+ days. Your code is not touched.",
         after: "Run npm install or pnpm install before working on one of these projects again. Never cleaned automatically.",
         safety: .manual, auto: false,
         isHere: { exists(npmCache) || hasTool("node") },
         measure: { projectMeasure(nodeTargets(minIdleDays: nodeIdleDays), folders: ["node_modules"], markers: ["package.json", "node_modules"], verb: "last touched") },
         clean: { reviewed in
             let targets = nodeTargets(minIdleDays: nodeIdleDays).filter { wasReviewed($0.path, reviewed) }
             guard !targets.isEmpty else { return .skipped("No idle projects") }
             if case .failed(let e) = removeAll(targets.map { "\($0.path)/node_modules" }) { return .failed(e) }
             return .done("Cleaned " + targets.map(\.name).joined(separator: ", "))
         }),
]

// MARK: - Places to review yourself (never cleaned by MacDoc)

struct ReviewSpot: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color
    let explain: String
    var bytes: Int64?
    var details: [String] = []
    /// Files listed one by one, each with a button to move it to the Trash.
    var files: [ReviewFile] = []
    /// Folder that the Open button shows in Finder.
    var openPath: String?
    /// What Delete all takes.
    var deletable: [ReviewFile] { files.filter { !$0.onlyAlone } }
}

struct ReviewFile: Identifiable, Equatable {
    let path: String
    let bytes: Int64
    var note: String? = nil
    /// For a project: the folders in it that go. The rest of it stays.
    var parts: [String] = []
    /// Set for an app, which goes through the uninstaller.
    var app: InstalledApp? = nil
    /// Delete all leaves it: a folder can hold anything, so it only goes when chosen by itself.
    var onlyAlone = false
    var id: String { path }
    var name: String { app?.name ?? (path as NSString).lastPathComponent }
}

/// The biggest files and folders directly in Downloads. Libraries, such as a Photos library, are folders too.
func largestDownloads(in dir: String = "\(home)/Downloads", except listed: Set<String>) -> [ReviewFile] {
    let entries = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }
    return sizesOf(entries.map { "\(dir)/\($0)" }).filter { !listed.contains($0.path) }.prefix(8).map {
        var isDir: ObjCBool = false
        // Gone or unreadable counts as a folder, so Delete all leaves it.
        let isFile = FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue
        return ReviewFile(path: $0.path, bytes: $0.bytes, onlyAlone: !isFile)
    }
}

let installerAfterDays = 30.0

/// Whether a file came from somewhere else. An installer you built yourself didn't.
func wasDownloaded(_ path: String) -> Bool {
    path.hasPrefix("\(home)/Downloads/")
        || ["com.apple.quarantine", "com.apple.metadata:kMDItemWhereFroms"].contains { (name: String) in getxattr(path, name, nil, 0, 0, 0) >= 0 }
}

/// Downloaded installers that have been on this Mac for a while, biggest first. Ones under 1 MB
/// are left out: they free next to nothing, or are kept online by a service such as iCloud.
func oldInstallers(in places: [String] = projectPlaces(), now: Date = Date()) -> [ReviewFile] {
    let added = Dictionary(findFiles(["*.dmg", "*.pkg", "*.mpkg", "*.xip"], in: places).filter(wasDownloaded).compactMap { path in
        dateAdded(path).flatMap { now.timeIntervalSince($0) >= installerAfterDays * 86400 ? (path, $0) : nil }
    }, uniquingKeysWith: { a, _ in a })
    return sizesOf(Array(added.keys)).filter { $0.bytes >= 1_000_000 }.map { file in
        ReviewFile(path: file.path, bytes: file.bytes, note: "Added \(added[file.path]!.formatted(.relative(presentation: .named)))")
    }
}

/// Apps you may not need any more, biggest first.
func unusedAppFiles() -> [ReviewFile] {
    let use = backgroundUse()
    return unusedApps(installedApps().filter(canUninstall), programs: use.programs, labels: use.labels).map { app in
        let note = app.lastUsed.map { "Last opened \($0.formatted(.relative(presentation: .named)))" }
            ?? app.settingsChanged.map { "Settings last changed \($0.formatted(.relative(presentation: .named)))" }
            ?? "No record of it being opened; added \(app.added!.formatted(.relative(presentation: .named)))"
        return ReviewFile(path: app.path, bytes: sizeOf([app.path]), note: note, app: app)
    }.sorted { $0.bytes > $1.bytes }
}

/// The cards that only exist while something was found.
let foundForReview: Set<String> = ["unusedApps", "installers"]

func measureReviewSpots() -> [ReviewSpot] {
    var spots: [ReviewSpot] = []
    let apps = unusedAppFiles(), installers = oldInstallers()
    func all(_ files: [ReviewFile]) -> Int64 { files.reduce(0) { $0 + $1.bytes } }
    if !apps.isEmpty {
        spots.append(ReviewSpot(id: "unusedApps", title: "Apps you may not need", symbol: "app.dashed", tint: .purple,
                                explain: "No sign of use for 3 months. macOS doesn't record every use, so check before you uninstall. Apps that are running or work in the background aren't listed.",
                                bytes: all(apps), files: apps))
    }
    if !installers.isEmpty {
        spots.append(ReviewSpot(id: "installers", title: "Old installers", symbol: "shippingbox.fill", tint: .orange,
                                explain: "Downloaded over a month ago. Once an app is installed you rarely need its installer; keep any you can't download again.",
                                bytes: all(installers), files: installers))
    }
    if !fullDiskAccess {
        spots.append(ReviewSpot(id: "locked", title: "Downloads, Trash and backups", symbol: "lock.fill", tint: .orange,
                                explain: "macOS protects these folders. Turn on Full Disk Access for MacDoc (see the card at the top) to see their sizes, with no pop-ups.",
                                bytes: nil, openPath: "\(home)/Downloads"))
        return spots
    }
    spots.append(ReviewSpot(id: "downloads", title: "Downloads", symbol: "arrow.down.circle.fill", tint: .cyan,
                            explain: "Files you downloaded. Delete what you no longer need; the biggest are listed here. Delete all leaves folders and libraries, which you can delete one by one.",
                            bytes: sizeOf(["\(home)/Downloads"]), files: largestDownloads(except: Set(installers.map(\.path))), openPath: "\(home)/Downloads"))
    spots.append(ReviewSpot(id: "trash", title: "Trash", symbol: "trash.fill", tint: .gray,
                            explain: "Deleted files still take space until the Trash is emptied. Emptying deletes them for good.",
                            bytes: nil, openPath: "\(home)/.Trash"))
    if exists(deviceBackups) {
        spots.append(ReviewSpot(id: "backups", title: "iPhone & iPad backups", symbol: "iphone.and.arrow.forward", tint: .blue,
                                explain: "Backups made by Finder. Delete old ones in Finder: select your device, then Manage Backups.",
                                bytes: sizeOf([deviceBackups]), openPath: deviceBackups))
    }
    if exists(xcodeArchives) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: xcodeArchives)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        spots.append(ReviewSpot(id: "archives", title: "Xcode archives", symbol: "archivebox.circle.fill", tint: .indigo,
                                explain: "App builds you archived for the App Store. Keep the ones you may need to debug crash reports.",
                                bytes: sizeOf([xcodeArchives]), details: names.suffix(5).map { $0 }, openPath: xcodeArchives))
    }
    let snapshots = sh("tmutil listlocalsnapshots / 2>/dev/null").out.split(separator: "\n").filter { $0.contains("com.apple") }
    if !snapshots.isEmpty {
        spots.append(ReviewSpot(id: "snapshots", title: "Time Machine local snapshots", symbol: "clock.arrow.circlepath", tint: .green,
                                explain: "macOS keeps these on your disk between backups and removes them by itself when space runs low.",
                                bytes: nil, details: ["\(snapshots.count) snapshot\(snapshots.count == 1 ? "" : "s")"]))
    }
    return spots
}

/// Deletes everything in the Trash. Needs Full Disk Access, which avoids asking
/// for a separate permission to control Finder.
func emptyTrash() -> Outcome {
    guard fullDiskAccess else { return .skipped("Needs Full Disk Access") }
    let trash = "\(home)/.Trash"
    let items = ((try? FileManager.default.contentsOfDirectory(atPath: trash)) ?? []).map { "\(trash)/\($0)" }
    let failed = items.filter { (try? FileManager.default.removeItem(atPath: $0)) == nil }
    return failed.isEmpty ? .done("Emptied the Trash") : .failed("Couldn't delete \(failed.count) item\(failed.count == 1 ? "" : "s")")
}
