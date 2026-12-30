// The Disk Space tab: how the disk splits up, a ring chart that starts at the whole disk (then any
// folder; inner ring: what's inside it; outer ring: the biggest items
// inside each of those), and the biggest single files.

import AppKit
import SwiftUI

// MARK: - Data

struct Node: Identifiable, Codable {
    let path: String
    var name: String
    let isDir: Bool
    var bytes: Int64?
    /// Protected by macOS privacy until MacDoc has Full Disk Access.
    var locked = false
    /// The items inside this one (only filled for the current folder's children).
    var children: [Node] = []
    var id: String { path }
}

/// Whether `path` is a library or bundle (a folder shown as one file, such as a Photos library),
/// or sits inside one. Its app looks after it: losing it, or a piece of it, loses everything in it.
func inPackage(_ path: String) -> Bool {
    var part = path
    while part.count > home.count, part != "/" {
        let ending = (part as NSString).pathExtension.lowercased()
        // The endings are for ones whose app isn't installed, which macOS shows as plain folders.
        if ending.hasSuffix("library") || ending.hasSuffix("bundle") || ["utm", "pvm", "vmwarevm"].contains(ending)
            || NSWorkspace.shared.isFilePackage(atPath: part) { return true }
        part = (part as NSString).deletingLastPathComponent
    }
    return false
}

struct BigFile: Identifiable, Codable {
    let path: String
    let bytes: Int64
    let modified: Date?
    /// A library or bundle, or a file inside one.
    let packaged: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { short((path as NSString).deletingLastPathComponent) }

    var inLibrary: Bool { path.hasPrefix("\(home)/Library/") }

    /// A plain explanation for files people shouldn't just delete.
    var hint: String? {
        if path.contains("com.docker.docker") { return "Docker's disk. Clean it from the Clean Up tab." }
        if path.contains("/EdgeUpdater/") || path.contains("/GoogleUpdater/") { return "An app updater's copy. It is replaced on the next update." }
        if path.contains("/claude-code") { return "A Claude Code version. Old versions are cleaned up by Claude itself." }
        if inLibrary { return "Inside an app's own data. Remove it from the app, not here." }
        if packaged && !path.hasSuffix(".app") { return "Part of a library. Manage it in the app that made it." }
        return nil
    }

    /// Only plain files outside app data and libraries can go to the Trash from here.
    var canTrash: Bool { !inLibrary && !packaged }
}

struct Segment: Identifiable, Codable {
    let id: String
    let name: String
    var bytes: Int64
    let symbol: String
    let explain: String
    /// Still being measured: the size so far, shown as a placeholder that fills in.
    var pending: Bool? = nil
    var isPending: Bool { pending == true }

    var color: Color {
        switch id {
        case "home": .purple
        case "apps": .blue
        case "sims": .teal
        case "shared": .indigo
        case "swap": .orange
        case "rest": .pink
        case "free": .green
        case "measuring": .gray
        default: .gray
        }
    }
}

/// What the What's Using Space tab measured, kept between launches so it doesn't
/// measure everything again each time the app starts.
struct SpaceSnapshot: Codable {
    /// Bumped when what's measured changes, so older saved results are measured again.
    static let currentVersion = 6
    var version = SpaceSnapshot.currentVersion
    var date: Date
    /// Free space plus swap when it was measured.
    var room: Int64
    var fullDiskAccess: Bool
    var folders: [String: [Node]]
    var segments: [Segment]
    var bigFiles: [BigFile]

    static let file = URL(fileURLWithPath: "\(home)/Library/Caches/local.diskhelper/space.json")

    static func load() -> SpaceSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(SpaceSnapshot.self, from: data)
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}

/// Space a file really takes on disk (0 for online-only cloud files and protected places).
func allocatedSize(_ path: String) -> Int64 {
    guard !isProtected(path) else { return 0 }
    let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.totalFileAllocatedSizeKey])
    return Int64(values?.totalFileAllocatedSize ?? 0)
}

/// Space used by macOS's own disk areas and by iPhone simulator disks, read from
/// the disk itself (no folder access needed).
func apfsVolumes() -> (macOS: Int64, simulators: Int64) {
    let data = sh("diskutil apfs list -plist").out.data(using: .utf8) ?? Data()
    guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let containers = plist["Containers"] as? [[String: Any]] else { return (0, 0) }
    var macOS: Int64 = 0, simulators: Int64 = 0
    for container in containers {
        let volumes = container["Volumes"] as? [[String: Any]] ?? []
        let roles = { (v: [String: Any]) in v["Roles"] as? [String] ?? [] }
        let isMain = volumes.contains { roles($0).contains("Data") }
        for volume in volumes {
            let bytes = (volume["CapacityInUse"] as? NSNumber)?.int64Value ?? 0
            if isMain, !Set(roles(volume)).isDisjoint(with: ["System", "Preboot", "Recovery"]) { macOS += bytes }
            if (volume["Name"] as? String ?? "").contains("Simulator") { simulators += bytes }
        }
    }
    return (macOS, simulators)
}

func isSymlink(_ path: String) -> Bool {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType) == .typeSymbolicLink
}

/// The whole disk: the ring's top level, split like the bar above it.
let diskRoot = "disk:"
/// /Library, Homebrew and /usr/local together.
let sharedRoot = "shared:"
let sharedFolders = ["/Library", "/opt/homebrew", "/usr/local"]

/// The items directly inside `path`, without measuring them. Protected places are
/// listed as locked; their contents are never read.
func listNodes(_ path: String) -> [Node] {
    if path == sharedRoot {
        return sharedFolders.filter { FileManager.default.fileExists(atPath: $0) }
            .map { Node(path: $0, name: ($0 as NSString).lastPathComponent == "homebrew" ? "Homebrew" : $0, isDir: true) }
    }
    guard !isProtected(path) else { return [] }
    let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    return names.compactMap { name in
        let full = (path as NSString).appendingPathComponent(name)
        if isProtected(full) { return Node(path: full, name: name, isDir: true, locked: true) }
        var isDir: ObjCBool = false
        guard !isSymlink(full), FileManager.default.fileExists(atPath: full, isDirectory: &isDir) else { return nil }
        return Node(path: full, name: name, isDir: isDir.boolValue)
    }
}

/// Measures one item and, for a folder, the items inside it (for the outer ring).
func measureNode(_ node: Node) -> Node {
    var node = node
    guard !node.locked else { return node }
    guard node.isDir else {
        node.bytes = allocatedSize(node.path)
        return node
    }
    if holdsProtected(node.path) {
        // Measure around the protected places inside it.
        node.children = listNodes(node.path).map { child in
            var child = child
            if !child.locked { child.bytes = child.isDir ? sizeOf([child.path]) : allocatedSize(child.path) }
            return child
        }
        node.bytes = node.children.reduce(0) { $0 + ($1.bytes ?? 0) }
    } else {
        // One du pass gives the folder's total and each folder directly inside it
        // (macOS du can't list files at the same time, so files are measured directly).
        var total: Int64 = 0
        // An app is one folder, Contents, so look inside that instead.
        let contents = node.path + "/Contents"
        let folder = node.path.hasSuffix(".app") && exists(contents) ? contents : node.path
        for line in sh("du -k -d 1 \(q(folder)) 2>/dev/null").out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0]) else { continue }
            let path = String(parts[1])
            if path == folder {
                total = kb * 1024
            } else {
                node.children.append(Node(path: path, name: (path as NSString).lastPathComponent, isDir: true, bytes: kb * 1024))
            }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = (folder as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let bytes = allocatedSize(path)
            if bytes > 0 { node.children.append(Node(path: path, name: name, isDir: false, bytes: bytes)) }
        }
        node.bytes = total
    }
    node.children.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    return node
}

// MARK: - Model

/// Whether the disk should be measured again. `room` is free space plus swap: swap comes and goes
/// with memory, which says nothing about your files.
func spaceIsStale(measured: Date, changed: Date, roomThen: Int64, roomNow: Int64, now: Date = Date()) -> Bool {
    if changed > measured { return true }                       // MacDoc removed something
    let age = now.timeIntervalSince(measured)
    if age > 86400 { return true }
    return age > 600 && abs(roomNow - roomThen) >= 2_000_000_000   // Finder, a download, Docker…
}

/// What's used but in none of the measured parts.
func restSegment(_ bytes: Int64) -> Segment {
    Segment(id: "rest", name: fullDiskAccess ? "Other" : "Locked folders", bytes: bytes,
            symbol: fullDiskAccess ? "questionmark.folder.fill" : "lock.fill",
            explain: fullDiskAccess ? "Snapshots, system data no app may read, and small changes since the last measurement."
                : "Desktop, Documents, Downloads, Trash, iCloud and apps' private data. Turn on Full Disk Access to see inside.")
}

/// A finished measurement with free space and swap as they are now, still adding up to the disk.
func updated(_ segments: [Segment], capacity: Int64, free: Int64, swap: Int64) -> [Segment] {
    var parts = segments.filter { $0.id != "rest" && $0.id != "free" }
    if let i = parts.firstIndex(where: { $0.id == "swap" }) { parts[i].bytes = swap }
    let rest = capacity - free - parts.reduce(0) { $0 + $1.bytes }
    if rest > 0 { parts.append(restSegment(rest)) }
    return parts + segments.filter { $0.id == "free" }.map { var s = $0; s.bytes = free; return s }
}

/// How much of the disk an update has measured, judged by the sizes found last time.
/// Never quite 1: the update is only done once every part is in.
func measuredShare(_ now: [Segment], of last: [Segment]) -> Double {
    let bytes = { (parts: [Segment]) in parts.filter { $0.id != "rest" && $0.id != "free" }.reduce(Int64(0)) { $0 + $1.bytes } }
    return min(Double(bytes(now)) / Double(max(bytes(last), 1)), 0.99)
}

@MainActor
final class SpaceModel: ObservableObject {
    @Published var current = diskRoot
    @Published var nodes: [Node] = []
    @Published var measuring = false
    @Published var segments: [Segment] = []
    @Published var bigFiles: [BigFile] = []
    @Published var trashing = false
    @Published var findingFiles = false
    /// When measuring the numbers shown began (nil while measuring for the first time).
    @Published var measuredAt: Date?
    /// Measuring again with the last numbers still on screen.
    @Published var updating = false
    /// How much of that is measured so far, from 0 to 1.
    @Published var updateShare = 0.0
    var log: (String) -> Void = { _ in }
    /// Called after something here was moved to the Trash.
    var changed: () -> Void = {}
    /// Free space plus swap when the numbers shown were measured.
    private var measuredRoom: Int64 = 0
    private var began = Date()
    private var cache: [String: [Node]] = [:]
    private var loadToken = UUID()
    var started = false   // true once measuring began (or a saved result was shown)

    /// Shows the last measurement straight away; only measures when there is none
    /// (or Full Disk Access changed what can be seen). "Measure again" updates it.
    func start() {
        guard !started else { return }
        started = true
        if let saved = SpaceSnapshot.load(), saved.version == SpaceSnapshot.currentVersion, saved.fullDiskAccess == fullDiskAccess, let rootNodes = saved.folders[diskRoot] {
            cache = saved.folders
            nodes = rootNodes
            segments = saved.segments
            bigFiles = saved.bigFiles
            measuredAt = saved.date
            measuredRoom = saved.room
            return
        }
        measureEverything()
    }

    /// Keeps used, free and swap right between measurements; the other parts stay as measured.
    func follow(free: Int64, capacity: Int64) {
        guard !overviewMeasuring, free > 0, capacity > 0, let root = cache[diskRoot] else { return }
        let segs = updated(segments, capacity: capacity, free: free, swap: swapSpace().total)
        let nodesNow = segs.map { seg in
            let path = SpaceModel.rootPath(seg.id)
            var node = root.first { $0.path == path } ?? Node(path: path, name: seg.name, isDir: false)
            node.bytes = seg.bytes
            return node
        }
        cache[diskRoot] = nodesNow
        liveRoot = nodesNow
        withAnimation(.spring(duration: 0.6)) {
            segments = segs
            if atRoot { nodes = nodesNow }
        }
    }

    /// Measures again in the background if the numbers no longer fit the disk.
    func refreshIfStale(changed: Date, free: Int64) {
        guard started, let measuredAt, !busy, free > 0 else { return }
        guard spaceIsStale(measured: measuredAt, changed: changed, roomThen: measuredRoom, roomNow: free + swapSpace().total) else { return }
        update()
    }

    /// Measures everything again in the background; the last numbers stay on screen until the new ones are in.
    private func update() {
        updating = true
        updateShare = 0
        began = Date()
        progress = Progress()
        // Folders opened from here on are measured afresh; these two are replaced when they're done.
        cache = cache.filter { $0.key == diskRoot || $0.key == home }
        while current.hasPrefix("/"), !exists(current), canGoUp { goUp() }
        if ![diskRoot, home].contains(current) { measure(current, list: listNodes(current)) }
        startOverview()
        measure(home, list: listNodes(home))
        findBigFiles()
    }

    /// The first measurement, with nothing to show yet: the parts fill in as they're measured.
    private func measureEverything() {
        began = Date()
        cache = [:]
        segments = []
        measuredAt = nil
        withAnimation { nodes = []; current = diskRoot }
        measuring = true
        progress = Progress()
        startOverview()
        measure(home, list: listNodes(home))
        findBigFiles()
    }

    // MARK: Whole disk, part by part

    /// What has been measured so far; each part lands on its own and the bar and ring fill in.
    private struct Progress {
        var capacity: Int64 = 0, free: Int64 = 0
        var macOS: Int64?, sims: Int64?, swap: Int64?, working: Int64?
        var apps: Node?
        var shared: [Node]?
        var home: [String: Node] = [:]
        var homeDone = false
        var isComplete: Bool {
            capacity > 0 && macOS != nil && working != nil && apps != nil && shared != nil && homeDone
        }
    }
    private var progress = Progress()

    /// The quick parts first (free space, macOS, simulators), then apps, shared tools and
    /// macOS's working files, each in its own task. Your files fill in as each folder is measured.
    private func startOverview() {
        Task.detached {
            let space = currentDiskSpace()
            let clearable = clearableSpace()
            let volumes = apfsVolumes()
            let swap = swapSpace().total
            await MainActor.run {
                self.progress.capacity = space.total
                self.progress.free = space.free + clearable
                self.progress.macOS = volumes.macOS
                self.progress.sims = volumes.simulators
                self.progress.swap = swap
                self.rebuild()
            }
        }
        Task.detached {
            let apps = measureNode(Node(path: "/Applications", name: "Applications", isDir: true))
            await MainActor.run { self.progress.apps = apps; self.rebuild() }
        }
        Task.detached {
            let shared = listNodes(sharedRoot).map(measureNode).sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
            await MainActor.run { self.progress.shared = shared; self.rebuild() }
        }
        Task.detached {
            let working = sizeOf(["/private/var/folders", "/private/var/db", "/private/var/vm"])
            await MainActor.run { self.progress.working = working; self.rebuild() }
        }
    }

    /// Splits the disk into its parts from what's known so far. Parts still being measured
    /// are marked pending, and the unmeasured rest shows as "Still measuring".
    private func rebuild() {
        let p = progress
        guard p.capacity > 0 else { return }
        let homeNodes = p.home.values.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        let homeBytes = homeNodes.reduce(0) { $0 + ($1.bytes ?? 0) }
        let apps = p.apps?.bytes ?? 0
        let shared = p.shared?.reduce(0) { $0 + ($1.bytes ?? 0) } ?? 0
        let macOS = (p.macOS ?? 0) + (p.working ?? 0)
        let sims = p.sims ?? 0, swap = p.swap ?? 0
        let used = p.capacity - p.free
        var segs = [
            Segment(id: "home", name: "Your files", bytes: homeBytes, symbol: "person.crop.circle.fill",
                    explain: fullDiskAccess ? "Everything in your home folder: projects, downloads, app data and caches."
                        : "Your home folder, except the locked folders.", pending: !p.homeDone),
            Segment(id: "apps", name: "Applications", bytes: apps, symbol: "square.grid.2x2.fill",
                    explain: "What the Applications folder takes on disk. System Settings can show more, as it also counts macOS's own apps and others kept elsewhere.", pending: p.apps == nil),
            Segment(id: "macos", name: "macOS", bytes: macOS, symbol: "apple.logo",
                    explain: "macOS itself, its startup and recovery areas, and its working files. Normal; can't be removed.",
                    pending: p.macOS == nil || p.working == nil),
        ]
        if sims > 0 {
            segs.append(Segment(id: "sims", name: "iPhone simulators", bytes: sims, symbol: "iphone",
                                explain: "For running apps in Xcode's simulator. Remove unused ones in Xcode → Settings → Components."))
        }
        segs.append(Segment(id: "shared", name: "Shared apps & tools", bytes: shared, symbol: "shippingbox.fill",
                            explain: "Homebrew and data apps keep for every user (/Library).", pending: p.shared == nil))
        if swap > 0 {
            segs.append(Segment(id: "swap", name: "Swap", bytes: swap, symbol: "memorychip.fill",
                                explain: "Memory moved onto the disk. Restarting clears it."))
        }
        let complete = !segs.contains { $0.isPending }
        if updating { updateShare = complete ? 0.99 : measuredShare(segs, of: segments) }
        if updating && !complete { return }   // the last numbers stay until all the new ones are in
        let rest = max(used - segs.reduce(0) { $0 + $1.bytes }, 0)
        if !complete {
            segs.append(Segment(id: "measuring", name: "Still measuring", bytes: rest, symbol: "hourglass",
                                explain: "Used space not measured yet. It moves into the parts above as they finish.", pending: true))
        } else if rest > 0 {
            segs.append(restSegment(rest))
        }
        segs.append(Segment(id: "free", name: "Free", bytes: p.free, symbol: "checkmark.circle.fill",
                            explain: swap > 0 ? "Space you can still use." : "Space you can still use. No swap right now."))

        // The ring's top level: the same parts as the bar, each holding what's inside it.
        let rootNodes: [Node] = segs.map { seg in
            var node = Node(path: SpaceModel.rootPath(seg.id), name: seg.name, isDir: ["home", "apps", "shared"].contains(seg.id), bytes: seg.bytes)
            switch seg.id {
            case "home": node.children = homeNodes.filter { ($0.bytes ?? 0) > 0 }.map { var n = $0; n.children = []; return n }
            case "apps": node.children = (p.apps?.children ?? []).map { var n = $0; n.name = n.name.replacingOccurrences(of: ".app", with: ""); return n }
            case "shared": node.children = (p.shared ?? []).map { var n = $0; n.children = []; return n }
            default: break
            }
            return node
        }
        withAnimation(.spring(duration: 0.8)) { segments = segs }
        liveRoot = rootNodes
        if complete { cache[diskRoot] = rootNodes }
        if current == diskRoot {
            measuring = !complete
            withAnimation(.spring(duration: 0.8)) { nodes = rootNodes }
        }
        if complete { saveIfComplete() }
    }

    /// The ring's top level while it is still filling in.
    private var liveRoot: [Node] = []

    /// Whether the whole-disk numbers are still coming in.
    var overviewMeasuring: Bool { segments.isEmpty || segments.contains { $0.isPending } }

    /// A measurement is under way; another waits until it's done.
    var busy: Bool { updating || overviewMeasuring || findingFiles }

    /// Saves once the whole disk has been measured.
    private func saveIfComplete() {
        guard cache[diskRoot] != nil, !findingFiles, !updating || progress.isComplete else { return }
        measuredAt = began
        measuredRoom = progress.free + (progress.swap ?? 0)
        updating = false
        SpaceSnapshot(date: measuredAt!, room: measuredRoom, fullDiskAccess: fullDiskAccess, folders: cache, segments: segments, bigFiles: bigFiles).save()
    }

    var total: Int64 { nodes.reduce(0) { $0 + ($1.bytes ?? 0) } }
    var lockedNodes: [Node] { nodes.filter(\.locked) }

    var atRoot: Bool { current == diskRoot }

    /// The way back up: Whole disk › Home › Projects…
    var crumbs: [(name: String, path: String)] {
        var result = [("Whole disk", diskRoot)]
        if current == sharedRoot { return result + [("Shared apps & tools", sharedRoot)] }
        let tops = [(home, "Home"), ("/Applications", "Applications")] + sharedFolders.map { ($0, $0 == "/opt/homebrew" ? "Homebrew" : $0) }
        guard let top = tops.first(where: { current == $0.0 || current.hasPrefix($0.0 + "/") }) else { return result }
        if sharedFolders.contains(top.0) { result.append(("Shared apps & tools", sharedRoot)) }
        result.append((top.1, top.0))
        var path = top.0
        for part in current.dropFirst(top.0.count).split(separator: "/") {
            path += "/" + part
            result.append((String(part), path))
        }
        return result
    }

    var canGoUp: Bool { crumbs.count > 1 }

    func goUp() { if canGoUp { open(crumbs[crumbs.count - 2].path) } }

    /// The colour a ring slice takes: the bar's colours at the top level.
    func color(for node: Node) -> Color? {
        guard atRoot else { return nil }
        return segments.first { Self.rootPath($0.id) == node.path }?.color
    }

    nonisolated static func rootPath(_ id: String) -> String {
        switch id {
        case "home": home
        case "apps": "/Applications"
        case "shared": sharedRoot
        default: "segment:" + id
        }
    }

    /// Lists a folder at once, then measures each item; the ring grows as sizes arrive.
    func open(_ path: String) {
        guard !isProtected(path) else { return }
        current = path
        if let cached = cache[path] {
            withAnimation(.spring(duration: 0.6)) { nodes = cached }
            measuring = false
            return
        }
        let list = listNodes(path)
        withAnimation(.spring(duration: 0.4)) { nodes = path == diskRoot ? liveRoot : list }
        // The whole disk appears once its first measurement finishes.
        measuring = path == diskRoot ? cache[diskRoot] == nil : true
        if path != diskRoot { measure(path, list: list) }
    }

    /// Measures each item in a folder; the ring grows as sizes arrive if you're looking at it.
    /// Keeps going when you look elsewhere, so the home folder always finishes.
    private func measure(_ path: String, list: [Node]) {
        let token = UUID(), began = began
        if current == path { loadToken = token }
        Task.detached {
            var results = list
            let order = list.filter { !$0.locked }.sorted { !$0.isDir && $1.isDir }
            await inParallel(order, measureNode) { node, measured in
                if let i = results.firstIndex(where: { $0.path == node.path }) { results[i] = measured }
                await MainActor.run {
                    if path == home {
                        self.progress.home[measured.path] = measured
                        self.rebuild()
                    }
                    guard self.loadToken == token, self.current == path,
                          let i = self.nodes.firstIndex(where: { $0.path == node.path }) else { return }
                    withAnimation(.spring(duration: 0.6)) {
                        self.nodes[i] = measured
                        self.nodes.sort { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
                    }
                }
            }
            let finished = results.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
            await MainActor.run {
                // Begun before the disk changed: not worth keeping.
                if self.began == began { self.cache[path] = finished }
                if self.current == path, self.loadToken == token || self.began == began {
                    self.measuring = false
                    withAnimation(.spring(duration: 0.6)) { self.nodes = finished }
                }
                if path == home {
                    for node in finished { self.progress.home[node.path] = node }
                    self.progress.homeDone = true
                    self.rebuild()
                }
            }
        }
    }

    /// The biggest single files and app copies in your home folder, found through Spotlight.
    func findBigFiles() {
        findingFiles = true
        Task.detached {
            let paths = sh("mdfind -0 -onlyin \(q(home)) 'kMDItemFSSize > 200000000' 2>/dev/null").out.split(separator: "\0").map(String.init)
            var files: [BigFile] = []
            for path in paths where exists(path) && !isSymlink(path) {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                let bytes = isDir.boolValue ? sizeOf([path]) : allocatedSize(path)
                guard bytes > 100_000_000 else { continue } // online-only cloud files take no space here
                let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                files.append(BigFile(path: path, bytes: bytes, modified: modified, packaged: inPackage(path)))
            }
            let top = Array(files.sorted { $0.bytes > $1.bytes }.prefix(20))
            await MainActor.run {
                withAnimation(.spring(duration: 0.6)) { self.bigFiles = top }
                self.findingFiles = false
                self.saveIfComplete()
            }
        }
    }

    /// Moves a file to the Trash after asking; it can be put back from the Trash.
    func confirmTrash(path: String, bytes: Int64) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move “\((path as NSString).lastPathComponent)” to the Trash?"
        alert.informativeText = "\(formatBytes(bytes)) in \(short((path as NSString).deletingLastPathComponent)). You can put it back from the Trash until you empty it; the space is only freed once the Trash is emptied."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            log("Moved to Trash: \(short(path)) (\(formatBytes(bytes)))")
            withAnimation(.spring) { bigFiles.removeAll { $0.path == path } }
            changed()
        } catch {
            log("Couldn't move \(short(path)) to the Trash: \(error.localizedDescription)")
        }
    }

    /// Moves every listed file that may go to the Trash, after asking.
    func confirmTrashAll() {
        let files = bigFiles.filter(\.canTrash)
        guard !files.isEmpty, !trashing else { return }
        guard confirmAll("Move all \(files.count) files to the Trash?", files.map { ($0.name, $0.bytes) },
                         "\(formatBytes(files.reduce(0) { $0 + $1.bytes })) in all. These can be your own videos, documents or apps, so check the list first. " + trashNote,
                         button: "Move All to Trash") else { return }
        trashing = true
        Task.detached {
            let stayed = trashFiles(files.map(\.path))
            await MainActor.run {
                self.trashing = false
                let left = Set(stayed.map(\.path))
                for file in files where !left.contains(file.path) { self.log("Moved to Trash: \(short(file.path)) (\(formatBytes(file.bytes)))") }
                stayed.forEach { self.log("Couldn't move \(short($0.path)) to the Trash: \($0.why)") }
                withAnimation(.spring) { self.bigFiles.removeAll { f in files.contains { $0.path == f.path } && !left.contains(f.path) } }
                if left.count < files.count { self.changed() }
                tellStayed(stayed.map { (($0.path as NSString).lastPathComponent, $0.why) })
            }
        }
    }

    /// "Measure again".
    func refresh() {
        guard !busy else { return }
        if measuredAt == nil { measureEverything() } else { update() }
    }
}

// MARK: - Ring chart

let ringPalette: [Color] = [.purple, .blue, .cyan, .teal, .green, .yellow, .orange, .pink, .indigo, .mint, .red, .brown]

/// One slice of the ring chart.
struct Slice: Identifiable {
    let id: String
    let name: String
    let path: String?          // folder to open when clicked (nil for files and "everything else")
    let bytes: Int64
    let start: Double          // fraction of the circle, 0...1
    let end: Double
    let ring: Int              // 1 inner, 2 outer
    let color: Color
    let isRest: Bool
}

struct ArcShape: Shape {
    var start: Double
    var end: Double
    let inner: CGFloat
    let outer: CGFloat

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(start, end) }
        set { start = newValue.first; end = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let gap = min(0.002, (end - start) / 4)
        let a0 = Angle.radians((start + gap) * 2 * .pi - .pi / 2)
        let a1 = Angle.radians((end - gap) * 2 * .pi - .pi / 2)
        var p = Path()
        p.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
        p.addArc(center: center, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// Lays out the inner ring (items in the folder) and outer ring (biggest items inside each).
func makeSlices(_ nodes: [Node], color colorFor: (Node) -> Color? = { _ in nil }) -> [Slice] {
    let measured = nodes.filter { ($0.bytes ?? 0) > 0 }
    let total = Double(measured.reduce(0) { $0 + ($1.bytes ?? 0) })
    guard total > 0 else { return [] }
    var slices: [Slice] = []
    var cursor = 0.0
    var restBytes: Int64 = 0
    var colorIndex = 0
    for node in measured {
        let bytes = node.bytes ?? 0
        let share = Double(bytes) / total
        guard share >= 0.012 else { restBytes += bytes; continue }
        let color = colorFor(node) ?? ringPalette[colorIndex % ringPalette.count]
        if colorFor(node) == nil { colorIndex += 1 }
        let faded = node.path == "segment:free" || node.path == "segment:measuring"
        let start = cursor, end = cursor + share
        slices.append(Slice(id: node.path, name: node.name, path: node.isDir ? node.path : nil, bytes: bytes,
                            start: start, end: end, ring: 1, color: faded ? color.opacity(0.3) : color, isRest: faded))
        // Outer ring: the biggest items inside, then everything else in a faded slice.
        var inner = start
        var shown: Int64 = 0
        for (i, child) in node.children.prefix(8).enumerated() {
            let childBytes = child.bytes ?? 0
            let childShare = Double(childBytes) / total
            guard childShare >= 0.004 else { break }
            slices.append(Slice(id: child.path, name: child.name, path: child.isDir ? child.path : nil, bytes: childBytes,
                                start: inner, end: inner + childShare, ring: 2,
                                color: color.opacity(0.85 - Double(i) * 0.06), isRest: false))
            inner += childShare
            shown += childBytes
        }
        if !node.children.isEmpty, end - inner > 0.003 {
            slices.append(Slice(id: node.path + "#rest", name: "Everything else in \(node.name)", path: nil,
                                bytes: bytes - shown, start: inner, end: end, ring: 2, color: color.opacity(0.22), isRest: true))
        }
        cursor = end
    }
    if restBytes > 0 {
        slices.append(Slice(id: "#small", name: "Smaller items", path: nil, bytes: restBytes,
                            start: cursor, end: 1, ring: 1, color: .gray.opacity(0.5), isRest: true))
    }
    return slices
}

struct RingChart: View {
    @ObservedObject var space: SpaceModel
    @Binding var hovered: String?
    let size: CGFloat = 440
    @State private var sweep = 0.0

    var radii: (center: CGFloat, ring1: CGFloat, gap: CGFloat, ring2: CGFloat) { (84, 150, 156, 212) }

    var body: some View {
        let slices = makeSlices(space.nodes, color: space.color(for:))
        let r = radii
        let focus = slices.first { $0.id == hovered }
        ZStack {
            ForEach(slices) { s in
                ArcShape(start: s.start * sweep, end: s.end * sweep,
                         inner: s.ring == 1 ? r.center : r.gap, outer: s.ring == 1 ? r.ring1 : r.ring2)
                    .fill(s.color)
                    .opacity(hovered == nil || hovered == s.id || hovered == parentID(s, slices) ? 1 : 0.35)
                    .opacity(isPending(s, slices) ? 0.55 : 1)
                    .scaleEffect(hovered == s.id ? 1.025 : 1)
                    .shadow(color: hovered == s.id ? s.color.opacity(0.8) : .clear, radius: 10)
            }
            // Centre: the hovered slice, or the folder itself.
            VStack(spacing: 4) {
                if let focus {
                    Text(focus.name).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                    Text(formatBytes(focus.bytes)).font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("\(percent(focus.bytes))% of \(space.atRoot ? "the disk" : "this folder")").font(.caption).foregroundStyle(.secondary)
                    if focus.path != nil { Text("Click to open").font(.caption2).foregroundStyle(.tertiary) }
                } else {
                    Text(space.crumbs.last?.name ?? "").font(.headline).lineLimit(1)
                    Text(formatBytes(space.total)).font(.system(size: 26, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    if space.measuring {
                        ProgressView().controlSize(.small)
                    } else if space.canGoUp {
                        Label("Back", systemImage: "arrow.uturn.left").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: r.center * 1.6)
            .animation(.snappy, value: hovered)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = hit(point, slices)?.id
            case .ended: hovered = nil
            }
        }
        .gesture(SpatialTapGesture().onEnded { value in
            let d = hypot(value.location.x - size / 2, value.location.y - size / 2)
            if d < r.center {
                space.goUp()
            } else if let slice = hit(value.location, slices) {
                let target = slice.path ?? (slice.ring == 2 ? parentPath(slice, slices) : nil)
                if let target { hovered = nil; space.open(target) }
            }
        })
        .onAppear {
            withAnimation(.spring(duration: 1.2, bounce: 0.15)) { sweep = 1 }
        }
        .onChange(of: space.current) { _, _ in
            sweep = 0
            withAnimation(.spring(duration: 1.0, bounce: 0.15)) { sweep = 1 }
        }
    }

    /// A part of the whole disk (or something inside it) that is still being measured.
    func isPending(_ s: Slice, _ all: [Slice]) -> Bool {
        guard space.atRoot else { return false }
        let id = s.ring == 1 ? s.id : parentID(s, all) ?? ""
        return space.segments.contains { $0.isPending && SpaceModel.rootPath($0.id) == id }
    }

    func percent(_ bytes: Int64) -> Int { Int((Double(bytes) / Double(max(space.total, 1)) * 100).rounded()) }

    func parentID(_ s: Slice, _ all: [Slice]) -> String? {
        guard s.ring == 2 else { return nil }
        return all.first { $0.ring == 1 && $0.start <= s.start + 1e-9 && $0.end >= s.end - 1e-9 }?.id
    }

    func parentPath(_ s: Slice, _ all: [Slice]) -> String? {
        all.first { $0.ring == 1 && $0.start <= s.start + 1e-9 && $0.end >= s.end - 1e-9 }?.path
    }

    func hit(_ point: CGPoint, _ slices: [Slice]) -> Slice? {
        let dx = point.x - size / 2, dy = point.y - size / 2
        let d = hypot(dx, dy)
        let r = radii
        let ring: Int
        if d >= r.center && d <= r.ring1 { ring = 1 } else if d >= r.gap && d <= r.ring2 { ring = 2 } else { return nil }
        var angle = atan2(dx, -dy) / (2 * .pi)   // 0 at the top, clockwise
        if angle < 0 { angle += 1 }
        return slices.first { $0.ring == ring && angle >= $0.start && angle < $0.end }
    }
}

// MARK: - Views

struct SpaceView: View {
    @ObservedObject var space: SpaceModel
    @ObservedObject var model: Model
    @State private var hovered: String?
    /// The part of the bar being pointed at, in the bar or its legend.
    @State private var hoveredSegment: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !model.hasFullDiskAccess { FullDiskAccessCard(model: model) }
                overview
                folderPanel
                bigFilesPanel
            }
            .padding(24)
        }.themedScroll()
        .onAppear { space.start(); keepCurrent() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in keepCurrent() }
        .onChange(of: model.free) { keepCurrent() }
        .onChange(of: model.diskChangedAt) { keepCurrent() }
        .onChange(of: space.updating) { keepCurrent() }   // something may have changed meanwhile
    }

    /// Only while you're looking: measuring reads the whole home folder.
    func keepCurrent() {
        guard !model.isCleaning else { return }
        space.follow(free: model.free, capacity: model.total)
        guard NSApp.isActive else { return }
        space.refreshIfStale(changed: model.diskChangedAt, free: model.free)
    }

    // MARK: Overview

    // The bar's pieces are built in small steps: one long expression here
    // made the compiler on GitHub's Mac runners give up type-checking it.
    private func segmentWidth(_ s: Segment, in width: CGFloat) -> CGFloat {
        let total = max(space.segments.reduce(Int64(0)) { $0 + $1.bytes }, 1)
        let room = width - CGFloat(space.segments.count - 1) * 3
        return max(4, room * CGFloat(Double(s.bytes) / Double(total)))
    }

    private func segmentFill(_ s: Segment) -> AnyShapeStyle {
        if s.id == "free" { return AnyShapeStyle(s.color.opacity(0.25)) }
        if s.id == "measuring" { return AnyShapeStyle(s.color.opacity(0.08)) }
        return AnyShapeStyle(LinearGradient(colors: [s.color.opacity(0.75), s.color], startPoint: .top, endPoint: .bottom))
    }

    private func segmentBar(_ s: Segment, width: CGFloat, lit: String?) -> some View {
        let isLit = lit == s.id
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape
            .fill(segmentFill(s))
            .overlay { if s.isPending { PendingSweep(tint: s.id == "measuring" ? .white : s.color) } }
            .overlay { shape.strokeBorder(.white.opacity(isLit ? 0.9 : 0), lineWidth: 2) }
            .frame(width: width)
            .opacity(lit == nil || isLit ? 1 : 0.3)
            .scaleEffect(y: isLit ? 1.25 : 1)
            .shadow(color: isLit ? s.color.opacity(0.8) : .clear, radius: 8)
            .onHover { inside in
                if inside { hoveredSegment = s.id } else if hoveredSegment == s.id { hoveredSegment = nil }
            }
            .help("\(s.name): \(formatBytes(s.bytes))")
    }

    var overview: some View {
        let total = max(space.segments.reduce(Int64(0)) { $0 + $1.bytes }, 1)
        let free = space.segments.first { $0.id == "free" }?.bytes ?? 0
        let capacity = currentDiskSpace().total
        // Pointing at a top-level slice of the ring lights up the same part of the bar.
        let lit = hoveredSegment ?? (space.atRoot ? space.segments.first { SpaceModel.rootPath($0.id) == hovered }?.id : nil)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Where your disk space goes").font(.title3.bold())
                Spacer()
                if let at = space.measuredAt, !space.measuring {
                    Text("Measured \(at.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                }
                if space.updating || space.overviewMeasuring && !space.segments.isEmpty {
                    ProgressView().controlSize(.small)
                    Text(space.updating ? "Updating… \(Int(space.updateShare * 100))%" : "Measuring…")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Button { space.refresh() } label: { Label("Measure again", systemImage: "arrow.clockwise") }
                    .buttonStyle(.bordered).disabled(space.busy)
            }
            if space.segments.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Measuring the whole disk… this takes about a minute the first time.").foregroundStyle(.secondary)
                }
                Shimmer(tint: .purple).frame(height: 26)
            } else {
                // The sum, so you never have to add it up yourself.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(formatBytes((capacity > 0 ? capacity : total) - free)).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
                    Text("used").foregroundStyle(.secondary)
                    Text("+").foregroundStyle(.tertiary)
                    Text(formatBytes(free)).font(.system(.title2, design: .rounded).bold()).monospacedDigit().foregroundStyle(.green)
                    Text("free").foregroundStyle(.secondary)
                    Text("=").foregroundStyle(.tertiary)
                    Text(formatBytes(capacity > 0 ? capacity : total)).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
                    Text("disk capacity").foregroundStyle(.secondary)
                }
                Text("Free includes space macOS can clear by itself when it needs room, as in System Settings. Settings groups files by kind and MacDoc by where they are, so the parts below won't match its list.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 5) {
                    GeometryReader { geo in
                        HStack(spacing: 3) {
                            ForEach(space.segments) { s in
                                segmentBar(s, width: segmentWidth(s, in: geo.size.width), lit: lit)
                            }
                        }
                    }
                    .frame(height: 26)
                    // A scale under the bar: 0 to the full disk.
                    HStack {
                        Text("0").font(.caption2).foregroundStyle(.tertiary)
                        Spacer()
                        Text("\(formatBytes(capacity > 0 ? capacity : total))").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .animation(.spring(duration: 0.35), value: lit)
                .transition(.opacity)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .topLeading), count: 4),
                          alignment: .leading, spacing: 10) {
                    ForEach(space.segments) { s in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label(s.name, systemImage: s.symbol).font(.caption.bold()).foregroundStyle(s.color)
                                Spacer(minLength: 4)
                                Text("\(Int((Double(s.bytes) / Double(total) * 100).rounded()))%")
                                    .font(.caption.bold()).monospacedDigit().foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                Text(s.isPending && s.bytes == 0 ? "Measuring…" : formatBytes(s.bytes))
                                    .font(.system(.headline, design: .rounded)).monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundStyle(s.isPending ? .secondary : .primary)
                                if s.isPending && s.id != "measuring" {
                                    if s.bytes > 0 { Text("so far").font(.caption).foregroundStyle(.secondary) }
                                    ProgressView().controlSize(.mini)
                                }
                            }
                            Text(s.explain).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(s.color.opacity(lit == s.id ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(s.color.opacity(lit == s.id ? 0.5 : 0)))
                        .contentShape(Rectangle())
                        .onHover { inside in hoveredSegment = inside ? s.id : (hoveredSegment == s.id ? nil : hoveredSegment) }
                        .onTapGesture {
                            // Opens that part in the ring below, where it can be opened.
                            let path = SpaceModel.rootPath(s.id)
                            if path.hasPrefix("segment:") { space.open(diskRoot) } else { space.open(path) }
                        }
                    }
                }
                .animation(.easeOut(duration: 0.2), value: lit)
            }
        }
        .panel()
    }

    // MARK: Folder ring

    var folderPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What's taking space").font(.title3.bold())
                if space.measuring { ProgressView().controlSize(.small) }
                Spacer()
            }

            HStack(spacing: 4) {
                ForEach(Array(space.crumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    Button(crumb.name) { space.open(crumb.path) }
                        .buttonStyle(.borderless)
                        .font(index == space.crumbs.count - 1 ? .callout.bold() : .callout)
                }
                Spacer()
            }

            HStack(alignment: .top, spacing: 24) {
                RingChart(space: space, hovered: $hovered)
                // As tall as the ring; scrolls, and follows what you point at on the ring.
                ScrollViewReader { proxy in
                    ScrollView {
                        legend.padding(.trailing, 12)
                    }.themedScroll()
                    .onChange(of: hovered) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id) } }
                    }
                }
                .frame(height: 440)
            }
            Text("Starts with the whole disk, split like the bar above. Inner ring: what's in this place. Outer ring: the biggest items inside each of those; the faded part is everything else. Hover to see details, click to go inside, click the middle to go back.")
                .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .panel()
    }

    var legend: some View {
        let slices = makeSlices(space.nodes, color: space.color(for:)).filter { $0.ring == 1 }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(slices) { s in
                HStack(spacing: 10) {
                    Circle().fill(s.color).frame(width: 10, height: 10)
                    Text(s.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(formatBytes(s.bytes)).font(.subheadline.bold()).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).opacity(s.path == nil ? 0 : 1)
                }
                .padding(.vertical, 5).padding(.horizontal, 10)
                .background(hovered == s.id ? s.color.opacity(0.18) : .white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onHover { inside in hovered = inside ? s.id : (hovered == s.id ? nil : hovered) }
                .onTapGesture { if let p = s.path { hovered = nil; space.open(p) } }
                .contextMenu {
                    if s.id.hasPrefix("/") {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.id)]) }
                    }
                }
                // The biggest items inside, matching the outer ring.
                let inside = (space.nodes.first { $0.path == s.id }?.children ?? [])
                    .filter { Double($0.bytes ?? 0) / Double(max(space.total, 1)) >= 0.004 }.prefix(3)
                ForEach(Array(inside)) { child in
                    HStack(spacing: 8) {
                        Rectangle().fill(s.color.opacity(0.6)).frame(width: 2, height: 14)
                        Text(child.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(formatBytes(child.bytes ?? 0)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.leading, 26).padding(.trailing, 30)
                    .background(hovered == child.id ? s.color.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onHover { inside in hovered = inside ? child.id : (hovered == child.id ? nil : hovered) }
                    .onTapGesture { if child.isDir { hovered = nil; space.open(child.path) } }
                }
            }
            ForEach(space.lockedNodes) { node in
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.orange).frame(width: 10)
                    Text(node.name).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text("Needs Full Disk Access").font(.caption).foregroundStyle(.orange)
                }
                .padding(.vertical, 5).padding(.horizontal, 10)
            }
            if slices.isEmpty && space.lockedNodes.isEmpty && !space.measuring {
                Text("This folder is empty.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(.spring(duration: 0.5), value: slices.map(\.id))
    }

    // MARK: Big files

    var bigFilesPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Biggest files").font(.title3.bold())
                if space.findingFiles { ProgressView().controlSize(.small) }
                Spacer()
            }
            Text("Single files and app copies over 100 MB that are really on this Mac (online-only cloud files are left out).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let mine = space.bigFiles.filter(\.canTrash).count
            if mine > 0 {
                ListCount(text: mine == space.bigFiles.count ? "\(mine) files" : "\(space.bigFiles.count) files, \(mine) you can delete here",
                          button: "Delete all…", disabled: space.trashing) { space.confirmTrashAll() }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 6) {
                ForEach(space.bigFiles) { file in
                    BigFileRow(file: file) { space.confirmTrash(path: file.path, bytes: file.bytes) }
                        .transition(.listRow)
                }
            }
            .rowsStayInside()
            if space.bigFiles.isEmpty && !space.findingFiles {
                Text("No big files found.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .panel()
    }
}

/// Asks, once, for the single permission that lets MacDoc see every folder without pop-ups.
struct FullDiskAccessCard: View {
    @ObservedObject var model: Model
    @State private var showSteps = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "lock.shield.fill").font(.system(size: 26)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Some folders are locked").font(.headline)
                Text("Turn on Full Disk Access once, and MacDoc can measure Downloads, Documents and the rest.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Show me how") { showSteps = true }.buttonStyle(.borderedProminent).tint(.orange)
        }
        .panel(highlight: .orange)
        .sheet(isPresented: $showSteps) { AccessSheet(model: model) }
    }
}

func openFullDiskAccessSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
        NSWorkspace.shared.open(url)
    }
}

/// macOS applies Full Disk Access when the app starts, so start a fresh copy.
func relaunch() {
    let path = Bundle.main.bundlePath
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", "sleep 1; open \(q(path))"]
    try? task.run()
    NSApp.terminate(nil)
}

struct BigFileRow: View {
    let file: BigFile
    let trash: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(file.folder).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                if let hint = file.hint {
                    Text(hint).font(.caption2).foregroundStyle(.yellow.opacity(0.8)).lineLimit(1)
                } else if let modified = file.modified {
                    Text("Changed \(modified.formatted(.relative(presentation: .named)))").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Text(formatBytes(file.bytes)).font(.subheadline.bold()).monospacedDigit()
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.bordered).controlSize(.small).help("Show in Finder")
            if file.canTrash {
                Button(action: trash) { Image(systemName: "trash") }
                    .buttonStyle(.bordered).controlSize(.small).help("Move to Trash")
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(.white.opacity(hovering ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering = $0 }
    }
}

/// A soft light sweeping across a part of the bar that is still being measured.
struct PendingSweep: View {
    let tint: Color

    var body: some View { Sweep(tint: tint) }
}
