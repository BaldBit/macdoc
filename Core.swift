// Shell helpers, measurements and the list of things MacDoc can clean.

import AppKit
import Foundation
import SwiftUI

// MARK: - Shell helpers

let home = FileManager.default.homeDirectoryForCurrentUser.path
let logFile = "\(home)/Library/Logs/MacDoc.log"

/// Apps opened from Finder don't get the shell's PATH, so build one that finds
/// Homebrew, Docker, uv and the newest nvm Node (where pnpm lives). macOS's own folders come
/// first: other programs can write to the rest, and must not stand in for `rm` or `du`.
let toolPATH: String = {
    var dirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/Library/pnpm"]
    let nvm = "\(home)/.nvm/versions/node"
    if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
        dirs += versions
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(nvm)/\($0)/bin" }
    }
    return dirs.joined(separator: ":")
}()

/// Whether a command-line tool is installed.
func hasTool(_ name: String) -> Bool {
    toolPATH.split(separator: ":").contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(name)") }
}

/// Whether Apple's developer tools are installed. Without them, just running `xcrun` makes macOS
/// ask to install them; `xcode-select -p` only answers.
func hasDeveloperTools() -> Bool { sh("xcode-select -p >/dev/null 2>&1").code == 0 }

@discardableResult
func sh(_ command: String) -> (code: Int32, out: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-c", command]
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = toolPATH
    process.environment = env
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

/// Runs slow work on each item, a few at a time, and hands over each result as it finishes.
/// The work gets threads of its own: waiting on `du` in Swift's small shared pool would hold up
/// the live readings.
func inParallel<Item, Result>(_ list: [Item], limit: Int = 4, _ work: @escaping (Item) -> Result,
                              finished: (Item, Result) async -> Void) async {
    await withTaskGroup(of: (Item, Result).self) { group in
        var next = list.makeIterator()
        func startNext() {
            guard let item = next.next() else { return }
            group.addTask {
                await withCheckedContinuation { done in
                    DispatchQueue.global().async { done.resume(returning: (item, work(item))) }
                }
            }
        }
        for _ in 0..<limit { startNext() }
        for await (item, result) in group {
            await finished(item, result)
            startNext()
        }
    }
}

func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

// MARK: - Privacy-protected places
//
// macOS asks the user before an app reads these. MacDoc asks for one
// permission (Full Disk Access) instead, and until it has it, never touches
// them, so scanning never pops up a permission request.

let protectedPaths: [String] = {
    let lib = "\(home)/Library"
    return ["\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads", "\(home)/.Trash",
            "\(home)/Pictures/Photos Library.photoslibrary", "\(home)/Music", "\(home)/Movies/TV",
            "\(lib)/Containers", "\(lib)/Group Containers", "\(lib)/Daemon Containers",
            "\(lib)/Mail", "\(lib)/Messages", "\(lib)/Safari", "\(lib)/Calendars", "\(lib)/Reminders",
            "\(lib)/Cookies", "\(lib)/HomeKit", "\(lib)/Suggestions", "\(lib)/Biome", "\(lib)/IdentityServices",
            "\(lib)/Accounts", "\(lib)/Sharing", "\(lib)/Metadata", "\(lib)/PersonalizationPortrait",
            "\(lib)/Mobile Documents", "\(lib)/CloudStorage", "\(lib)/Autosave Information", "\(lib)/Trial",
            "\(lib)/Application Support/AddressBook", "\(lib)/Application Support/CallHistoryDB",
            "\(lib)/Application Support/CallHistoryTransactions", "\(lib)/Application Support/MobileSync",
            "\(lib)/Application Support/com.apple.TCC", "\(lib)/Application Support/Knowledge",
            "\(lib)/Application Support/FileProvider", "\(lib)/Application Support/com.apple.sharedfilelist",
            "\(lib)/Application Support/FaceTime", "\(lib)/Application Support/Dock",
            "\(lib)/Application Support/DifferentialPrivacy", "\(lib)/Application Support/com.apple.avfoundation",
            "\(lib)/Application Support/Google/Chrome", "\(lib)/Application Support/Microsoft Edge",
            "\(lib)/Application Support/CloudDocs", "\(lib)/Assistant/SiriVocabulary", "\(lib)/com.apple.aiml.instrumentation",
            "\(lib)/AppleMediaServices", "\(lib)/DuetExpertCenter", "\(lib)/IntelligencePlatform", "\(lib)/Shortcuts",
            "\(lib)/Weather", "\(lib)/ContainerManager", "\(lib)/Photos", "\(lib)/CoreFollowUp", "\(lib)/StatusKit",
            "\(lib)/DoNotDisturb", "\(lib)/Caches/CloudKit", "\(lib)/Caches/com.apple.Safari",
            "\(lib)/Caches/com.apple.containermanagerd"]
}()

/// These can only be read with Full Disk Access, and reading them never pops up a
/// request. Several are tried because which ones exist differs between Macs and
/// macOS versions.
func checkFullDiskAccess() -> Bool {
    let files = ["\(home)/Library/Application Support/com.apple.TCC/TCC.db",
                 "/Library/Application Support/com.apple.TCC/TCC.db",
                 "\(home)/Library/Safari/Bookmarks.plist",
                 "\(home)/Library/Safari/CloudTabs.db"]
    for file in files {
        if let handle = FileHandle(forReadingAtPath: file) { try? handle.close(); return true }
    }
    for folder in ["\(home)/Library/Safari", "\(home)/Library/Mail", "\(home)/Library/Messages"] {
        if (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil { return true }
    }
    return false
}

/// Updated by the app whenever it refreshes; read from any thread.
nonisolated(unsafe) var fullDiskAccess = checkFullDiskAccess()

/// True for a place MacDoc must not touch right now.
func isProtected(_ path: String) -> Bool {
    !fullDiskAccess && protectedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
}

/// True when a protected place sits somewhere inside `path`, so it can't be measured in one go.
func holdsProtected(_ path: String) -> Bool {
    !fullDiskAccess && protectedPaths.contains { $0.hasPrefix(path + "/") }
}

func exists(_ path: String) -> Bool { !isProtected(path) && FileManager.default.fileExists(atPath: path) }

private func duKB(_ paths: [String]) -> Int64 {
    guard !paths.isEmpty else { return 0 }
    let out = sh("du -skc " + paths.map(q).joined(separator: " ") + " 2>/dev/null | tail -1").out
    return Int64(out.split(separator: "\t").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "") ?? 0
}

/// Bytes on disk used by the given paths. Missing and protected paths count as 0;
/// folders that hold protected places are measured around them.
func sizeOf(_ paths: [String]) -> Int64 {
    let present = paths.filter(exists)
    let plain = present.filter { !holdsProtected($0) }
    var bytes = duKB(plain) * 1024
    for path in present where holdsProtected(path) {
        let children = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        bytes += sizeOf(children.map { (path as NSString).appendingPathComponent($0) })
    }
    return bytes
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

func short(_ path: String) -> String { path.replacingOccurrences(of: home, with: "~") }

func daysSinceModified(_ path: String) -> Double? {
    guard let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
    return Date().timeIntervalSince(date) / 86400
}

/// When a file or app arrived in its folder.
func dateAdded(_ path: String) -> Date? {
    let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
    return values?.addedToDirectoryDate ?? values?.creationDate
}

func ago(_ days: Double) -> String {
    switch days {
    case ..<1: return "today"
    case ..<2: return "yesterday"
    default: return "\(Int(days)) days ago"
    }
}

/// Space macOS counts as free although it's still in use: caches and copies it clears by itself when
/// room is needed. System Settings and Finder count it too. Takes a few hundredths of a second.
func clearableSpace() -> Int64 {
    let keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
    guard let values = try? URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: keys),
          let all = values.volumeAvailableCapacityForImportantUsage, let now = values.volumeAvailableCapacity else { return 0 }
    return max(all - Int64(now), 0)
}

/// Really free bytes on the data volume (matches `df`), without what macOS could clear.
func currentDiskSpace() -> (free: Int64, total: Int64) {
    guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/System/Volumes/Data") else { return (0, 0) }
    return ((attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0, (attrs[.systemSize] as? NSNumber)?.int64Value ?? 0)
}

/// Memory macOS has moved to the disk, and the size of the files holding it.
func swapSpace() -> (used: Int64, total: Int64) {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return (0, 0) }
    return (Int64(usage.xsu_used), Int64(usage.xsu_total))
}

/// Days since the Mac started.
func daysSinceBoot() -> Double {
    var boot = timeval()
    var size = MemoryLayout<timeval>.size
    guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return 0 }
    return (Date().timeIntervalSince1970 - Double(boot.tv_sec)) / 86400
}

// MARK: - Outcome of one cleanup

enum Outcome {
    case done(String), skipped(String), failed(String)

    var text: String {
        switch self { case .done(let t), .skipped(let t), .failed(let t): return t }
    }
}

func removeAll(_ paths: [String]) -> Outcome {
    let present = paths.filter(exists)
    guard !present.isEmpty else { return .skipped("Nothing to remove") }
    let r = sh("rm -rf " + present.map(q).joined(separator: " "))
    return r.code == 0 ? .done("Removed \(present.count) folder\(present.count == 1 ? "" : "s")") : .failed(r.out)
}

func command(_ cmd: String) -> Outcome {
    let r = sh(cmd + " 2>&1 | grep -v '^ *$' | tail -1; exit ${pipestatus[1]}")
    return r.code == 0 ? .done(r.out.isEmpty ? "Done" : r.out) : .failed(r.out.isEmpty ? "Failed" : r.out)
}

// MARK: - Projects (Flutter and Node build folders)

struct Project {
    let path: String
    var name: String { path.replacingOccurrences(of: home + "/", with: "") }

    /// Days since the project was last touched: the newest of a commit or
    /// checkout (.git/index), an install, or a build.
    func idleDays(_ markers: [String]) -> Double {
        ([".git/index"] + markers).compactMap { daysSinceModified("\(path)/\($0)") }.min() ?? 0
    }
}

/// Everywhere in the home folder someone may keep a project: all of it except apps' own data
/// (Library and hidden folders), apps, and places MacDoc may not read yet.
func projectPlaces(in folder: String = home) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        .filter { !$0.hasPrefix(".") && $0 != "Library" && $0 != "Applications" }
        .map { "\(folder)/\($0)" }.filter(exists)
}

/// Whether a folder belongs to the Flutter SDK itself, which needs its own .dart_tool folders.
func inFlutterSDK(_ path: String) -> Bool {
    var folder = path
    while folder.count > 1 {
        if FileManager.default.fileExists(atPath: "\(folder)/bin/flutter") { return true }
        folder = (folder as NSString).deletingLastPathComponent
    }
    return false
}

/// Files whose name matches one of `names`, wherever they are in `places`. Skips hidden, dependency
/// and build folders, apps and photo libraries.
/// Paths are split at NUL, the one character a name can't hold: a line break in a folder's
/// name would otherwise read as a path to somewhere else.
func findFiles(_ names: [String], in places: [String]) -> [String] {
    guard !places.isEmpty else { return [] }
    let skip = (["-name '.?*'", "-name node_modules", "-name build", "-name '*.app'", "-name '*.photoslibrary'"]
        + (fullDiskAccess ? [] : protectedPaths.map { "-path \(q($0))" })).joined(separator: " -o ")
    let wanted = names.map { "-iname \(q($0))" }.joined(separator: " -o ")
    let cmd = "find \(places.map(q).joined(separator: " ")) -maxdepth 9 \\( \(skip) \\) -prune -o -type f \\( \(wanted) \\) -print0 2>/dev/null"
    return sh(cmd).out.split(separator: "\0").map(String.init)
        .filter { path in places.contains { path == $0 || path.hasPrefix($0 + "/") } }
}

/// Folders holding `marker`: a project is known by what's in it, not by where it is.
func findProjects(marker: String, in places: [String] = projectPlaces()) -> [Project] {
    findFiles([marker], in: places).map { Project(path: ($0 as NSString).deletingLastPathComponent) }
}

let flutterCaches = ["build", ".dart_tool"]
let flutterMarkers = ["pubspec.yaml"] + flutterCaches
let flutterAutoIdleDays = 14.0
let nodeIdleDays = 30.0

/// Automatic cleaning, which shows no list first, also wants the .dart_tool folder Flutter leaves
/// behind: proof that Flutter made the build folder next to it, not you.
func flutterTargets(minIdleDays: Double, automatic: Bool = false, in places: [String] = projectPlaces()) -> [Project] {
    findProjects(marker: "pubspec.yaml", in: places).filter { p in
        !inFlutterSDK(p.path) && (automatic ? [".dart_tool"] : flutterCaches).contains { exists("\(p.path)/\($0)") }
            && p.idleDays(flutterMarkers) >= minIdleDays
    }
}

func nodeTargets(minIdleDays: Double) -> [Project] {
    findProjects(marker: "package.json").filter { p in
        exists("\(p.path)/node_modules") && p.idleDays(["package.json", "node_modules"]) >= minIdleDays
    }
}

// MARK: - Docker and Simulator

func dockerRunning() -> Bool { sh("docker info >/dev/null 2>&1").code == 0 }

/// Prunes Docker. A clean you asked for may start Docker when it's off, and quits it again afterwards.
/// An automatic one keeps stopped containers, which can hold data that is nowhere else.
func dockerPrune(automatic: Bool) -> Outcome {
    let wasRunning = dockerRunning()
    if !wasRunning {
        guard !automatic else { return .skipped("Docker is not running") }
        sh("open -a Docker")
        var up = false
        for _ in 0..<60 {
            if dockerRunning() { up = true; break }
            sleep(3)
        }
        guard up else { return .failed("Docker did not start") }
    }
    if automatic { return command("{ docker image prune -a -f && docker builder prune -a -f; }") }
    let outcome = command("docker system prune -a -f")
    if case .done = outcome { rememberDockerFreeable(0) }
    if !wasRunning { sh("osascript -e 'quit app \"Docker Desktop\"' 2>/dev/null || osascript -e 'quit app \"Docker\"'") }
    return outcome
}

// Docker's disk image never shrinks below what it holds, so measure only what a
// prune can free. That needs Docker running; when it is off, use the last figure.
let dockerFreeableKey = "dockerFreeable"
let dockerCheckedKey = "dockerFreeableChecked"

/// "5.849GB (72%)" -> bytes (Docker uses decimal units).
func parseDockerSize(_ text: String) -> Int64 {
    let token = text.split(separator: " ").first.map(String.init) ?? ""
    let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
    for (unit, factor) in units where token.hasSuffix(unit) {
        return Int64((Double(token.dropLast(unit.count)) ?? 0) * factor)
    }
    return 0
}

func rememberDockerFreeable(_ bytes: Int64) {
    UserDefaults.standard.set(Double(bytes), forKey: dockerFreeableKey)
    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: dockerCheckedKey)
}

func dockerMeasure() -> Measurement {
    let total = sizeOf([dockerData])
    let totalNote = total > 0 ? "Docker takes \(formatBytes(total)) in all; the rest is its system, images in use and volumes"
        : "Docker's total size shows once MacDoc has Full Disk Access"
    if dockerRunning() {
        // Volumes are kept by the prune, so they don't count.
        let rows = sh("docker system df --format '{{.Type}}|{{.Size}}|{{.Reclaimable}}'").out.split(separator: "\n").map {
            $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        }.filter { $0.count == 3 }
        let freeable = rows.filter { $0[0] != "Local Volumes" }.reduce(Int64(0)) { $0 + parseDockerSize($1[2]) }
        rememberDockerFreeable(freeable)
        return Measurement(bytes: freeable, note: "can be freed now",
                           details: rows.map { "\($0[0]): \($0[1]) used, \($0[2]) can be freed\($0[0] == "Local Volumes" ? " (kept)" : "")" } + [totalNote])
    }
    let checked = UserDefaults.standard.double(forKey: dockerCheckedKey)
    guard checked > 0 else {
        return Measurement(bytes: 0, note: "Docker is off; open Docker and measure again to see what can be freed",
                           details: [totalNote])
    }
    let freeable = Int64(UserDefaults.standard.double(forKey: dockerFreeableKey))
    let when = Date(timeIntervalSince1970: checked).formatted(date: .abbreviated, time: .shortened)
    return Measurement(bytes: freeable, note: "Docker is off; last checked \(when)",
                       details: ["Docker is off, so this is the figure from \(when).", totalNote])
}

let simulatorFolder = "\(home)/Library/Developer/CoreSimulator"

/// Simulated devices that no installed iOS version can run.
func unavailableSimulatorDevices() -> [(path: String, label: String)] {
    guard exists(simulatorFolder), hasDeveloperTools() else { return [] }
    let json = sh("xcrun simctl list -j devices unavailable 2>/dev/null").out
    guard let data = json.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let byRuntime = root["devices"] as? [String: [[String: Any]]] else { return [] }
    return byRuntime.flatMap { runtime, devices in
        let os = (runtime.split(separator: ".").last.map(String.init) ?? runtime)
            .replacingOccurrences(of: "-", with: " ")
        return devices.compactMap { d -> (String, String)? in
            guard let udid = d["udid"] as? String else { return nil }
            return ("\(simulatorFolder)/Devices/\(udid)", "\(d["name"] as? String ?? "Device") (\(os))")
        }
    }
}

// MARK: - Cleanup items

struct Measurement {
    var bytes: Int64 = 0
    var note: String? = nil
    /// Exactly what would be deleted: folders, projects, devices.
    var details: [String] = []
    /// The folders behind `details`, for items that look for them again when cleaning.
    var folders: Set<String> = []
    /// The same folders one by one, for items whose folders can also go one at a time.
    var files: [ReviewFile] = []
}

enum Safety {
    case safe, slower, manual

    var label: String {
        switch self {
        case .safe: return "Safe"
        case .slower: return "Safe · next build slower"
        case .manual: return "Check first"
        }
    }

    var color: Color {
        switch self {
        case .safe: return .green
        case .slower: return .yellow
        case .manual: return .orange
        }
    }
}

struct Item: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color
    /// What gets deleted, in plain words.
    let removes: String
    /// What happens afterwards.
    let after: String
    let safety: Safety
    /// Included in automatic runs.
    let auto: Bool
    /// Whether this Mac has what the item is for. Without it, the item isn't shown or run.
    var isHere: () -> Bool = { true }
    let measure: () -> Measurement
    /// `reviewed` holds the folders you were shown before agreeing; nil when run by the schedule.
    let clean: (_ reviewed: Set<String>?) -> Outcome
}

/// Whether a folder found while cleaning was also shown before you agreed (the schedule shows nothing).
func wasReviewed(_ folder: String, _ reviewed: Set<String>?) -> Bool { reviewed?.contains(folder) ?? true }

