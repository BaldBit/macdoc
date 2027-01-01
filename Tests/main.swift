import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAILED line \(line): \(what)") }
}

// MARK: Uninstaller

let root = NSTemporaryDirectory() + "macdoc-tests-\(getpid())"
let places = LibraryPlaces(user: "\(root)/user", system: "\(root)/system")
func make(_ path: String) {
    try! FileManager.default.createDirectory(atPath: "\(root)/\(path)", withIntermediateDirectories: true)
    try! Data(count: 10_000).write(to: URL(fileURLWithPath: "\(root)/\(path)/file"))
}
func app(_ name: String, _ id: String, names: [String] = [], helpers: [String] = []) -> InstalledApp {
    InstalledApp(path: "/Applications/\(name).app", name: name, bundleID: id,
                 names: Set((names + [name]).map { $0.lowercased() }), helperIDs: Set(helpers.map { $0.lowercased() }))
}
for p in ["user/Caches/com.maker.tool", "user/Caches/com.maker.tool.ShipIt", "user/Caches/com.maker.toolbox", "user/Caches/com.maker.tool.pro",
          "user/Preferences/com.maker.tool.plist", "user/Group Containers/ABCDE12345.com.maker.tool", "user/Group Containers/ABCDE12345.Shared",
          "user/Containers/com.maker.tool-helper", "user/Containers/com.maker.shared", "user/Application Support/Tool", "user/Application Support/Electron",
          "user/Application Support/Maker/Tool", "user/Application Support/Maker/Other", "user/Application Support/Tool Pro",
          "system/LaunchDaemons/com.maker.tool.plist", "user/Caches/com.gone.app", "user/Preferences/com.gone.app.plist",
          "user/Caches/com.apple.thing", "user/Preferences/org.sparkle-project.Sparkle.plist", "user/Application Scripts/group.com.family.shared", "user/Caches/com.maker.removed", "user/Caches/com.elsewhere.app", "user/Caches/Something"] { make(p) }

let tool = app("Tool", "com.maker.Tool", names: ["Electron"], helpers: ["com.maker.tool-helper", "com.maker.shared", "org.sparkle.updater"])
let pro = app("Tool Pro", "com.maker.tool.pro", helpers: ["com.maker.shared"])
let apps = [tool, pro]
let found = leftovers(of: tool, among: apps, places: places)
func has(_ p: String, _ m: Leftover.Match) -> Bool { found.contains { $0.path == "\(root)/\(p)" && $0.match == m } }
check(has("user/Caches/com.maker.tool", .exact), "own cache")
check(has("user/Caches/com.maker.tool.ShipIt", .exact), "own helper cache")
check(has("user/Preferences/com.maker.tool.plist", .exact), "preferences")
check(has("user/Group Containers/ABCDE12345.com.maker.tool", .exact), "group container")
check(has("user/Containers/com.maker.tool-helper", .exact), "embedded helper")
check(has("user/Application Support/Tool", .name) && has("user/Application Support/Maker/Tool", .name), "matched by name only")
check(found.contains { $0.path.hasSuffix("LaunchDaemons/com.maker.tool.plist") && $0.needsAdmin }, "system file needs an administrator")
check(found.count == 8, "nothing else: \(found.map(\.path))")
check(found.allSatisfy { $0.bytes > 0 }, "sizes measured")
check(leftovers(of: tool, among: apps + [InstalledApp(path: "/Users/x/Tool.app", name: "Tool", bundleID: "com.maker.tool", names: ["tool"], helperIDs: [])], places: places).isEmpty,
      "a second copy keeps its data")
check(!belongs("com.maker.other", to: "com.maker") && !belongs("com", to: "com"), "vague identifiers claim nothing")

let gone = orphans(among: apps, places: places, isInstalled: { $0.hasPrefix("com.elsewhere") })
check(gone.map(\.id) == ["com.gone.app"] && gone.first?.files.count == 2, "only the app that's gone: \(gone.map(\.id))")

check(places.mayRemove("\(root)/user/Caches/x"), "entry may go")
check(places.mayRemove("\(root)/user/Application Support/Maker/Tool"), "maker's child may go")
for bad in ["user/Caches", "user/Preferences/ByHost", "user", "user/Documents/x", "user/Caches/a/b/c", "user/Containers/a/b", "user/Caches/../x", "system/Caches/x"] {
    check(!places.mayRemove("\(root)/\(bad)"), "must refuse \(bad)")
}
let refused = trashLeftovers([Leftover(path: "\(root)/user", bytes: 0, match: .exact, needsAdmin: false)], places: places)
check(refused.count == 1 && FileManager.default.fileExists(atPath: "\(root)/user"), "refuses a path outside the rules")

// MARK: Cleaning

let suite = "macdoc-tests-\(getpid())", prefs = UserDefaults(suiteName: suite)!
func due(free: Int64 = 5 * gb) -> Bool { autoCleanDue(prefs, free: free, total: 500 * gb, now: 1_800_000_000) }
prefs.set(true, forKey: "autoClean")
check(!due(), "nothing is cleaned before the welcome screen is finished")
prefs.set(true, forKey: "onboarded")
check(due() && !due(free: 50 * gb), "cleans only when space is low")
prefs.set(1_800_000_000 - 3600, forKey: "lastAutoClean")
check(!due(), "at most once a day")
prefs.removeObject(forKey: "lastAutoClean"); prefs.set(false, forKey: "autoClean")
check(!due(), "stays off when switched off")
prefs.removePersistentDomain(forName: suite)

let projects = "\(root)/projects"
for p in ["projects/plain", "projects/two\nlines", "projects/plain/node_modules/dep"] {
    make(p); try! Data().write(to: URL(fileURLWithPath: "\(root)/\(p)/package.json"))
}
check(Set(findProjects(marker: "package.json", in: [projects]).map(\.path)) == ["\(projects)/plain", "\(projects)/two\nlines"],
      "a line break in a name stays part of it: \(findProjects(marker: "package.json", in: [projects]).map(\.path))")
check(sizesOf(["\(projects)/plain", "\(projects)/two\nlines"]).map(\.path) == ["\(projects)/plain"], "sizes only for paths asked about")
check(wasReviewed("/a", nil) && wasReviewed("/a", ["/a"]) && !wasReviewed("/b", ["/a"]) && !wasReviewed("/a", []), "only what was shown goes")
check(sh("command -v rm du find").out.split(separator: "\n").allSatisfy { $0.hasPrefix("/bin/") || $0.hasPrefix("/usr/bin/") }, "macOS's own tools are used")

// MARK: Startup items

let printed = "disabled services = {\n\t\t\"com.a.on\" => enabled\n\t\t\"com.a.off\" => disabled\n\t\t\"com.a.old\" => true\n\t}"
check(parseDisabled(printed) == ["com.a.off", "com.a.old"], "disabled labels")
check(parseRunning("PID\tStatus\tLabel\n12\t0\tcom.a.on\n-\t0\tcom.a.off") == ["com.a.on"], "running labels")

// MARK: History

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func reading(_ minute: Double, cpu: Double = 10, pressure: Int = 1, swap: Int64 = 0, free: Int64 = 100 * gb, battery: Int? = nil,
             onPower: Bool = true, slept: Double? = nil, apps: [AppShare] = []) -> Reading {
    Reading(date: t0.addingTimeInterval(minute * 60), cpu: cpu, memory: 0.5, pressure: pressure, swap: swap, free: free,
            battery: battery, onPower: onPower, slept: slept, apps: apps)
}
let calm = (0..<600).map { reading(Double($0), battery: 90, onPower: true) }
check(findEvents(calm).isEmpty, "a calm day has no events")
check(findEvents([]).isEmpty && findEvents([reading(0)]).isEmpty, "empty history")

let busyApp = AppShare(k: "/Applications/Docker.app", c: 70, m: 11 * gb, w: 0)
var e = findEvents((0..<30).map { reading(Double($0), cpu: 10...15 ~= $0 && $0 != 12 ? 95 : 10, apps: 10...15 ~= $0 ? [busyApp] : []) })
check(e.count == 1 && e[0].kind == .processor && e[0].culprit == busyApp.k, "one slowdown across a breather: \(e)")
check(findEvents((0..<30).map { reading(Double($0), cpu: $0 == 10 ? 95 : 10) }).isEmpty, "a single busy minute doesn't count")
e = findEvents((0..<10).map { reading(Double($0), cpu: 95, apps: [AppShare(k: "cli:x", c: 5, m: 0, w: 0)]) })
check(e.count == 1 && e[0].culprit == nil, "doesn't blame an app that explains little")
e = findEvents((0..<30).map { reading(Double($0), pressure: $0 >= 10 ? 4 : 1, swap: $0 >= 12 ? 3 * gb : 0, apps: [busyApp]) })
check(e.contains { $0.kind == .memory && $0.title == "Memory ran out" && $0.detail.contains("3 GB") }, "memory: \(e)")

let writer = AppShare(k: "/Applications/Xcode.app", c: 1, m: gb, w: gb)
e = findEvents((0..<120).map { reading(Double($0), free: 100 * gb - Int64(min(max($0 - 20, 0), 8)) * gb, apps: 21...28 ~= $0 ? [writer] : []) })
check(e.count == 1 && e[0].kind == .space && e[0].title.contains("8 GB") && e[0].culprit == writer.k, "space loss: \(e)")
e = findEvents((0..<120).map { reading(Double($0), swap: $0 > 50 ? 6 * gb : 0, free: $0 > 50 ? 94 * gb : 100 * gb) })
check(e.first { $0.kind == .space }?.detail.contains("swap") == true, "swap explains lost space")

e = findEvents((0..<90).map { reading(Double($0), battery: 90 - $0 / 2, onPower: false, apps: [busyApp]) })
check(e.count == 1 && e[0].kind == .battery && e[0].title.contains("90% to 46%"), "battery drain: \(e)")
check(findEvents((0..<90).map { reading(Double($0), battery: 90 - $0 / 6, onPower: false) }).isEmpty, "normal battery use")
e = findEvents([reading(0, battery: 90, onPower: false), reading(480, battery: 60, onPower: false, slept: 28800)])
check(e.count == 1 && e[0].kind == .sleepBattery, "sleep drain: \(e)")
check(findEvents([reading(0, battery: 90, onPower: false), reading(480, battery: 60, onPower: true, slept: 28800)]).isEmpty, "plugged in again, so unknown")

/// A week, a reading every ten minutes; `minutes` of each day's start are spent off the cable.
func cabled(days: Int = 7, percent: Int? = 100, unplugged minutes: Int = 0) -> [Reading] {
    (0..<days * 144).map { reading(Double($0 * 10), battery: percent, onPower: $0 * 10 % 1440 >= minutes) }
}
check(staysFull(cabled()) && staysFull(cabled(unplugged: 120)), "always plugged in and full")
check(!staysFull(cabled(unplugged: 180)), "used without the cable often enough")
check(!staysFull(cabled(percent: 80)), "a charge limit is on")
check(!staysFull(cabled(percent: nil)) && !staysFull([]), "no battery, or no history")
check(!staysFull(cabled(days: 3)), "too few days to tell")

check(batteryHealth(inReport: #"{"SPPowerDataType":[{"_name":"x"},{"sppower_battery_health_info":{"sppower_battery_health_maximum_capacity":"91%"}}]}"#) == 91, "health as macOS reports it")
check(batteryHealth(inReport: #"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_cycle_count":60}}]}"#) == nil && batteryHealth(inReport: "") == nil, "no health reported")

func sample(_ pid: pid_t, _ path: String, cpu: UInt64, written: UInt64) -> ProcSample {
    ProcSample(pid: pid, path: path, footprint: 1000, cpuNanos: cpu, written: written)
}
let shares = appShares(previous: [1: sample(1, "/opt/a", cpu: 5_000_000_000, written: 500), 2: sample(2, "/opt/b", cpu: 9_000_000_000, written: 900)],
                       current: [1: sample(1, "/opt/a", cpu: 11_000_000_000, written: 700), 2: sample(2, "/opt/c", cpu: 3_000_000_000, written: 50)], coreSeconds: 60)
check(shares.first { $0.k == "cli:a" }.map { $0.c == 10 && $0.w == 200 } == true, "share since the last reading: \(shares)")
check(shares.first { $0.k == "cli:c" }.map { $0.c == 5 && $0.w == 50 } == true, "a reused process number starts fresh")

let store = HistoryStore(folder: "\(root)/history")
store.add(reading(-60 * 24 * 9))
for m in 0..<3 { store.add(reading(Double(m), apps: [busyApp])) }
let files = try! FileManager.default.contentsOfDirectory(atPath: store.folder)
check(files.count == 1, "old days are deleted: \(files)")
let file = "\(store.folder)/\(files[0])"
check((try! FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int) == 0o600, "history is private")
let handle = FileHandle(forWritingAtPath: file)!
handle.seekToEndOfFile(); handle.write(Data("{\"date\":12,\n".utf8)); try! handle.close()
store.add(reading(3))
check(store.load(since: t0.addingTimeInterval(-60)).count == 4, "a damaged line costs only itself")
store.deleteAll()
check(store.load(since: .distantPast).isEmpty, "history deleted")

let week = (0..<10080).map { reading(Double($0), cpu: Double($0 % 100), pressure: $0 % 50 < 5 ? 2 : 1, free: (100 - Int64($0 % 700) / 40) * gb,
                                     battery: 100 - $0 % 100, onPower: $0 % 300 < 100, apps: [busyApp, writer]) }
let began = Date()
_ = findEvents(week)
check(Date().timeIntervalSince(began) < 5, "a week is read quickly")
print(String(format: "A week of readings took %.2f s", Date().timeIntervalSince(began)))

// MARK: Running things side by side

let lock = NSLock(), ready = DispatchSemaphore(value: 0)
var active = 0, most = 0, handed: [Int] = []
Task.detached {
    await inParallel(Array(0..<20), limit: 3, { n -> Int in
        lock.withLock { active += 1; most = max(most, active) }
        usleep(5_000)
        lock.withLock { active -= 1 }
        return n * 2
    }) { n, result in handed.append(result == n * 2 ? n : -1) }
    await inParallel([Int](), { $0 }) { _, _ in handed.append(-1) }
    ready.signal()
}
ready.wait()
check(handed.sorted() == Array(0..<20), "every item is handed over once, with its own result: \(handed)")
check((2...3).contains(most), "runs side by side, never more than the limit: \(most)")

// MARK: Other people's Macs

check([128, 245, 500, 2000].map { lowSpaceLimit(disk: $0 * gb) / gb } == [10, 15, 25, 25], "low space suits the disk")
check([8, 16, 32, 128].map { swapLimit(memory: UInt64($0) << 30) } == [4, 8, 16, 16], "swap limit suits the memory")
let someone = "\(root)/someone"
func flutterProject(_ path: String, _ parts: [String]) {
    for part in parts { make("someone/\(path)/\(part)") }
    try! Data().write(to: URL(fileURLWithPath: "\(someone)/\(path)/pubspec.yaml"))
    for item in ["", "/pubspec.yaml"] + parts.map({ "/" + $0 }) {
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86400)], ofItemAtPath: "\(someone)/\(path)\(item)")
    }
}
let anywhere = ["my stuff/2024/client's app", "Desktop/app", "Größe/a/b/c/app", "work"]
for path in anywhere { flutterProject(path, ["build", ".dart_tool"]) }
flutterProject("Documents/handmade", ["build"])
for path in ["Library/thing", ".hidden/thing", "Applications/thing", "sdk/flutter/packages/tool"] { flutterProject(path, ["build", ".dart_tool"]) }
make("someone/sdk/flutter/bin/flutter")
func found(automatic: Bool, days: Double = 14) -> Set<String> {
    Set(flutterTargets(minIdleDays: days, automatic: automatic, in: projectPlaces(in: someone)).map { String($0.path.dropFirst(someone.count + 1)) })
}
check(found(automatic: true) == Set(anywhere), "projects are found wherever they are, and nothing else: \(found(automatic: true))")
check(found(automatic: false) == Set(anywhere + ["Documents/handmade"]), "a build folder Flutter may not have made is only offered for review: \(found(automatic: false))")
check(found(automatic: true, days: 60).isEmpty, "projects used lately are left alone")

let measured = projectMeasure([Project(path: "\(projects)/plain")], folders: ["node_modules"], markers: [], verb: "last touched")
check(measured.files.map(\.path) == Array(measured.folders) && measured.bytes == measured.files[0].bytes && measured.bytes > 0,
      "a project's row carries the folder that cleaning checks: \(measured)")

for folder in ["Photos Library.photoslibrary/originals", "Edit.fcpbundle", "Win.utm", "library"] { make("big/\(folder)") }
check(["Photos Library.photoslibrary", "Photos Library.photoslibrary/originals/file", "Edit.fcpbundle/file", "Win.utm/file"].allSatisfy { inPackage("\(root)/big/\($0)") }
      && !inPackage("\(root)/big/library/file"), "libraries and what's inside them can't be deleted as big files")

for folder in ["Trip", "Photos Library.photoslibrary"] { make("downloads/\(folder)") }
for name in ["film.mp4", "listed.dmg", ".hidden"] { try! Data(repeating: 7, count: 100_000).write(to: URL(fileURLWithPath: "\(root)/downloads/\(name)")) }
var downloads = ReviewSpot(id: "downloads", title: "", symbol: "", tint: .cyan, explain: "")
downloads.files = largestDownloads(in: "\(root)/downloads", except: ["\(root)/downloads/listed.dmg"])
check(Set(downloads.files.map(\.name)) == ["Trip", "Photos Library.photoslibrary", "film.mp4"] && downloads.deletable.map(\.name) == ["film.mp4"],
      "folders and libraries in Downloads are listed, but Delete all leaves them: \(downloads.deletable.map(\.name))")

// MARK: Apps and installers you may not need

let today = Date(timeIntervalSince1970: 1_800_000_000)
func aged(_ name: String, used: Double?, added: Double?) -> InstalledApp {
    var a = app(name, "com.maker.\(name.lowercased())")
    a.lastUsed = used.map { today.addingTimeInterval(-$0 * 86400) }; a.added = added.map { today.addingTimeInterval(-$0 * 86400) }
    return a
}
let shelf = [aged("Old", used: 200, added: 400), aged("Recent", used: 5, added: 400), aged("NoRecord", used: nil, added: 120),
             aged("New", used: nil, added: 10), aged("Unknown", used: nil, added: nil), aged("Running", used: 200, added: 400),
             aged("Helper", used: 200, added: 400), aged("Updated", used: 200, added: 3), aged("Run", used: 200, added: 400)]
var changed = aged("Changed", used: nil, added: 400); changed.settingsChanged = today.addingTimeInterval(-13 * 86400)
let idle = unusedApps(shelf + [changed], programs: ["/Applications/Running.app/Contents/MacOS/x"], labels: ["com.maker.helper.agent"], now: today).map(\.name)
check(idle == ["Old", "NoRecord", "Run"], "only apps with no sign of use: \(idle)")

let kept = "\(root)/installers"
for folder in ["a b/c", "node_modules", "made"] { make("installers/\(folder)") }
func installer(_ path: String, bytes: Int = 2_000_000, downloaded: Bool = true) {
    try! Data(repeating: 7, count: bytes).write(to: URL(fileURLWithPath: "\(kept)/\(path)"))
    if downloaded { _ = "0081;0;Safari;".withCString { setxattr("\(kept)/\(path)", "com.apple.quarantine", $0, 14, 0, 0) } }
}
installer("a b/c/App's one.DMG"); installer("top.pkg"); installer("node_modules/x.dmg"); installer("tiny.dmg", bytes: 5000)
installer("made/mine.dmg", downloaded: false); installer("photo.jpg")
let later = Date(timeIntervalSinceNow: 40 * 86400)
let old = Set(oldInstallers(in: [kept], now: later).map(\.name))
check(old == ["App's one.DMG", "top.pkg"], "downloaded installers anywhere, not ones you made: \(old)")
check(oldInstallers(in: [kept]).isEmpty, "new installers are left out")

check(hasTool("ls") && !hasTool("no-such-tool-here"), "finds installed tools only")

// MARK: When the disk is measured again

let present = Date()
func stale(age: TimeInterval, changed: TimeInterval? = nil, room: Int64 = 0) -> Bool {
    spaceIsStale(measured: present - age, changed: changed.map { present - $0 } ?? .distantPast, roomThen: 20 * gb, roomNow: 20 * gb + room, now: present)
}
check(!stale(age: 3600), "nothing changed: keep the numbers")
check(stale(age: 60, changed: 10), "MacDoc removed something since: measure again, however recent")
check(stale(age: 60, changed: 59), "removed while measuring: measure again")
check(!stale(age: 60, changed: 90), "removed before measuring: already counted")
check(stale(age: 3600, room: 3 * gb) && stale(age: 3600, room: -3 * gb), "space came or went outside MacDoc")
check(!stale(age: 3600, room: gb), "small changes don't count")
check(!stale(age: 300, room: 3 * gb), "outside changes: not more than every 10 minutes")
check(stale(age: 90000), "over a day old")

func part(_ id: String, _ size: Int64) -> Segment { Segment(id: id, name: id, bytes: size * gb, symbol: "", explain: "") }
func sizes(_ segments: [Segment]) -> [String: Int64] { Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0.bytes / gb) }) }
let disk = [part("home", 100), part("swap", 4), part("rest", 6), part("free", 30)]
check(sizes(updated(disk, capacity: 140 * gb, free: 31 * gb, swap: 4 * gb)) == ["home": 100, "swap": 4, "rest": 5, "free": 31], "used and free follow the disk")
check(sizes(updated(disk, capacity: 140 * gb, free: 33 * gb, swap: gb)) == ["home": 100, "swap": 1, "rest": 6, "free": 33], "swap going back is not a change in your files")
check(sizes(updated([part("home", 110), part("free", 30)], capacity: 140 * gb, free: 29 * gb, swap: 0)) == ["home": 110, "rest": 1, "free": 29], "new use shows as other until it's measured")
check(updated(disk, capacity: 140 * gb, free: 40 * gb, swap: 4 * gb).allSatisfy { $0.bytes >= 0 }, "no part goes below nothing")
check(ChartLayerView.step(width: 800, count: 2, slots: 81) == 800 && ChartLayerView.step(width: 800, count: 41, slots: 81) == 20, "a chart with few readings spreads them over its whole width")
check(ChartLayerView.step(width: 800, count: 81, slots: 81) == 10 && ChartLayerView.step(width: 800, count: 200, slots: 81) == 10 && ChartLayerView.step(width: 800, count: 0, slots: 81) == 800, "a full chart keeps its scale")
check(measuredShare([part("home", 26), part("swap", 0)], of: disk) == 0.25, "update progress: measured so far against last time, leaving out free and other")
check(measuredShare([part("home", 200)], of: disk) == 0.99 && measuredShare([], of: []) == 0, "update progress never says done before it is")
check(clearableSpace() >= 0 && currentDiskSpace().free + clearableSpace() <= currentDiskSpace().total, "clearable space is within the disk")

// MARK: Which app a process belongs to

check(owner(of: "/Applications/Docker.app/Contents/MacOS/Docker Desktop.app/").key == dockerApp, "an app inside an app belongs to the outer one")

func usage(_ id: String, _ memory: UInt64) -> AppUsage {
    AppUsage(id: id, name: id, subtitle: "", icon: NSImage(), isApp: true, isSystem: false, pids: [], memory: memory, cpu: 0)
}
let tips = memoryTips([usage("edge", 2_000_000_000), usage("other", 9_000_000_000), usage("docker", 5_000_000_000), usage("chrome", 400_000_000)],
                      bundleID: { ["edge": "com.microsoft.edgemac", "docker": "com.docker.docker", "chrome": "com.google.Chrome"][$0] })
let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
let used = groupUsage(previous: [1: sample(1, "/opt/a", cpu: 5_000_000_000, written: 0), 2: sample(2, "/opt/b", cpu: 9_000_000_000, written: 0)],
                      current: [1: sample(1, "/opt/a", cpu: 6_000_000_000, written: 0), 2: sample(2, "/opt/c", cpu: 500_000_000, written: 0)], seconds: 2)
func share(_ name: String) -> Double { (used.first { $0.name == name }?.cpu ?? -1) * cores }
check(abs(share("a") - 50) < 0.01, "an app's share is of all cores over the time between readings")
check(abs(share("c") - 25) < 0.01, "a program that just started counts from its start")
var older = sample(3, "/opt/a", cpu: 600_000_000_000, written: 700)
older.age = 3600
check(groupUsage(previous: [:], current: [3: older], seconds: 2).first?.cpu == 0, "a process missed by the last reading doesn't count its whole life")
check(appShares(previous: [:], current: [3: older], coreSeconds: 60 * cores).first.map { $0.c == 0 && $0.w == 0 } == true, "nor in the history")
check(abs(unlistedShare(busy: 90, apps: used) + used.reduce(0) { $0 + $1.cpu } - 90) < 0.01, "the listed apps and the rest add up to the whole")
func load(_ name: String, _ cpu: Double, system: Bool = false) -> AppUsage {
    AppUsage(id: name, name: name, subtitle: "", icon: NSImage(), isApp: true, isSystem: system, pids: [], memory: 0, cpu: cpu)
}
check(findEvents((0..<30).map { reading(Double($0), cpu: 97) }).first?.title == "The processor was flat out"
      && findEvents((0..<30).map { reading(Double($0), cpu: 90) }).first?.title == "The processor was working hard", "flat out is only said from 95%")
check(busiestApps([load("c", 3), load("macOS", 30, system: true), load("a", 17), load("b", 11)], busy: 61) == "Busiest apps: a and b.", "the two busiest apps are named, not macOS")
check(busiestApps([load("a", 17), load("b", 1)], busy: 20) == "Busiest app: a.", "an app that hardly works isn't named")
check(busiestApps([load("macOS", 30, system: true), load("a", 6)], busy: 50) == "Mostly macOS and short-lived programs. Busiest app: a.", "macOS is named when it does most of the work")
check(busiestApps([load("macOS", 30, system: true)], busy: 50) == "Mostly macOS and short-lived programs.", "with no busy app, only macOS is named")
check(unlistedShare(busy: 1, apps: used) == 0 || cores > 75, "the rest is never below zero")
check(tips.map(\.id) == ["docker", "edge"], "memory tips: big apps we have steps for, biggest first: \(tips.map(\.id))")

check(!accessSteps(review: false, inApplications: true).joined().contains("Drag") && accessSteps(review: false, inApplications: true, canDrag: true).joined().contains("Drag"), "dragging is only suggested beside the tile")
check(accessSteps(review: true, inApplications: true).joined().contains("Bypass System Protections") && !accessSteps(review: true, inApplications: true, canDrag: true).joined().contains("Drag"), "macOS 27.3 has its own steps")

check(isInApplications("/Applications/MacDoc.app") && isInApplications("/Users/x/Applications/MacDoc.app"), "both Applications folders count")
check(!isInApplications("/private/var/folders/ab/T/AppTranslocation/1/d/MacDoc.app") && !isInApplications("/Users/x/Downloads/MacDoc.app"), "a copy that wasn't moved is noticed")
check(accessSteps(review: true, inApplications: false) == accessSteps(review: false, inApplications: false), "moving MacDoc comes first on every macOS")

for review in [true, false] {
    let steps = accessSteps(review: review, inApplications: true).joined()
    check(steps.contains("Privacy & Security** ") && steps.contains("left sidebar") && steps.contains("Full Disk Access**") && steps.contains("right side"), "the steps name the page and where to look")
}

// MARK: Clipboard

func clip(_ name: String, age: Double = 0, pinned: Bool = false, bytes: Int = 1) -> Clip {
    Clip(id: UUID(), kind: .text, date: Date(timeIntervalSince1970: 1_800_000_000 - age), pinned: pinned, fingerprint: name, preview: name, bytes: bytes, app: "Notes")
}
let copiedAt = Date(timeIntervalSince1970: 1_800_000_000)
func names(_ clips: [Clip]) -> [String] { clips.map(\.fingerprint) }
let aged = [clip("pin", age: 1e7, pinned: true), clip("new", age: 10), clip("old", age: 3600)]
check(names(ClipRules.kept(aged, now: copiedAt, seconds: 3600)) == ["pin", "new"], "old items go, pinned ones stay")
check(names(ClipRules.kept(aged, now: copiedAt, seconds: 0)) == ["pin", "new", "old"], "0 keeps everything")
check(ClipRules.kept((0..<600).map { clip("\($0)") } + [clip("pin", pinned: true)], now: copiedAt, seconds: 0).count == ClipRules.mostItems + 1, "a limit on how many")
check(names(ClipRules.kept([clip("a", bytes: ClipRules.mostBytes), clip("b")], now: copiedAt, seconds: 0)) == ["a"], "a limit on their size")
let some = [clip("pin1", age: 50, pinned: true), clip("pin2", age: 60, pinned: true), clip("a", age: 10), clip("b", age: 20)]
func afterCopying(_ name: String) -> [Clip] { ClipRules.kept(ClipRules.adding(clip(name), to: some), now: copiedAt, seconds: 0) }
check(names(ClipRules.kept(some.reversed(), now: copiedAt, seconds: 0)) == names(some), "pinned first, then by latest copy")
check(names(afterCopying("c")) == ["pin1", "pin2", "c", "a", "b"], "new copies go under pinned ones")
check(names(afterCopying("b")) == ["pin1", "pin2", "b", "a"], "copied again, moves up")
check(names(afterCopying("pin2")) == ["pin2", "pin1", "a", "b"] && afterCopying("pin2")[0].pinned, "copied again, a pinned item stays pinned")
check(clip("Hello").matches("ell") && clip("x").matches("notes") && !clip("x").matches("y"), "search looks at text and app")

let display = CGRect(x: 0, y: 0, width: 1000, height: 800), popup = CGSize(width: 300, height: 400)
check(popupOrigin(size: popup, anchor: CGRect(x: 100, y: 600, width: 200, height: 20), screen: display) == CGPoint(x: 100, y: 194), "opens under the field")
check(popupOrigin(size: popup, anchor: CGRect(x: 900, y: 100, width: 50, height: 20), screen: display) == CGPoint(x: 700, y: 126), "above it at the bottom, and never off the side")
check(popupOrigin(size: popup, anchor: CGRect(x: 0, y: 390, width: 50, height: 300), screen: display).y == 400, "on screen when neither side has room")

let wide = CGRect(x: 0, y: 0, width: 1600, height: 900), viewer = CGSize(width: 640, height: 480)
check(viewerOrigin(size: viewer, popup: CGRect(x: 100, y: 300, width: 360, height: 440), screen: wide) == CGPoint(x: 468, y: 260), "the viewer opens to the right of the popup")
check(viewerOrigin(size: viewer, popup: CGRect(x: 1200, y: 0, width: 360, height: 440), screen: wide) == CGPoint(x: 552, y: 0), "to its left without room, and on screen")

MainActor.assumeIsolated {
    let board = NSPasteboard.withUniqueName(), store = ClipStore(folder: "\(root)/clipboard")
    let clipPrefs = UserDefaults(suiteName: suite)!
    clipPrefs.set(true, forKey: Clipboard.setting)
    let clipboard = Clipboard(store: store, board: board, defaults: clipPrefs)
    @MainActor func wait() { clipboard.finishSaving(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: store.folder)) ?? []).sorted() }
    @MainActor func put(_ write: () -> Void) { board.clearContents(); write(); clipboard.capture(); wait() }

    clipboard.update()
    put { board.setString("first", forType: .string); board.setData(Data("<b>first</b>".utf8), forType: .html) }
    put { board.setString("secret", forType: .string); board.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
    put { board.setString("  \n", forType: .string) }
    check(clipboard.clips.map(\.preview) == ["first"], "keeps text, not passwords or blanks: \(clipboard.clips.map(\.preview))")

    let picture = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
    put { board.setData(picture.tiffRepresentation!, forType: .tiff) }
    let imageClip = clipboard.clips.first
    check(imageClip?.kind == .image && imageClip.map { $0.width >= 40 && store.data($0.id, "png") != nil } == true, "images are kept as PNG")

    make("copied"); make("copied folder")
    let copiedFiles = ["\(root)/copied/file", "\(root)/copied folder"]
    put { board.writeObjects(copiedFiles.map { NSURL(fileURLWithPath: $0) }) }
    check(clipboard.clips.first?.kind == .files && clipboard.clips.first?.files.count == 2 && clipboard.clips.count == 3, "files are kept as files")

    let text = clipboard.clips.last!
    check(clipboard.copy(text) && board.string(forType: .string) == "first" && board.data(forType: .html) != nil, "pastes with formatting")
    check(clipboard.clips.last?.id == text.id, "pasting an item doesn't move it")
    clipboard.capture(); wait()
    check(clipboard.clips.count == 3, "its own paste isn't a new copy")
    check(clipboard.copy(text, plain: true) && board.string(forType: .string) == "first" && board.data(forType: .html) == nil, "pastes plain")
    let fileClip = clipboard.clips.first { $0.kind == .files }!
    check(clipboard.copy(fileClip) && (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.count == 2, "pastes files")
    try? FileManager.default.removeItem(atPath: copiedFiles[0])
    check(!clipboard.copy(fileClip), "says when a file is gone")

    func savePhoto(_ name: String, turned: Bool = false) -> String {
        let path = "\(root)/\(name)", image = NSBitmapImageRep(data: picture.tiffRepresentation!)!.cgImage!
        let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, image, [kCGImagePropertyOrientation: turned ? 6 : 1] as CFDictionary)
        CGImageDestinationFinalize(file)
        return path
    }
    let photo = savePhoto("photo.jpg"), turned = savePhoto("turned.jpg", turned: true)
    put { board.writeObjects([NSURL(fileURLWithPath: photo)]) }
    let wideClip = clipboard.clips[0]
    check(wideClip.kind == .files && wideClip.width == 2 * wideClip.height && store.picture(wideClip)?.path == photo, "a copied image file has a picture")
    put { board.writeObjects([NSURL(fileURLWithPath: turned)]) }
    check(clipboard.clips[0].height == 2 * clipboard.clips[0].width, "a photo stored on its side is the right way up")
    put { board.writeObjects([NSURL(fileURLWithPath: photo), NSURL(fileURLWithPath: turned)]) }
    check(store.picture(clipboard.clips[0]) == nil, "several files are a list")
    let access = fullDiskAccess
    fullDiskAccess = false
    var desktop = wideClip
    desktop.files = ["\(home)/Desktop/photo.jpg"]
    check(store.picture(desktop) == nil && store.picture(wideClip) != nil, "never looks where macOS would ask")
    fullDiskAccess = access

    clipboard.togglePin(text.id)
    check(clipboard.clips.first?.id == text.id && clipboard.clips.first?.pinned == true, "pinned goes on top")
    clipboard.finishSaving()
    check(store.load() == clipboard.clips, "the list survives a restart")
    let mode = (try? FileManager.default.attributesOfItem(atPath: store.url(text.id, "txt").path))?[.posixPermissions] as? Int
    check(mode == 0o600, "only this account can read it")
    clipboard.clear(); clipboard.finishSaving()
    check(clipboard.clips.map(\.id) == [text.id] && files() == ["\(text.id.uuidString).html", "\(text.id.uuidString).txt", "list.json"], "clear leaves the pinned item, and no contents behind: \(files())")
    clipboard.delete(text.id); clipboard.finishSaving()
    check(clipboard.clips.isEmpty && files() == ["list.json"], "deleting removes its contents")
    try? Data("damaged".utf8).write(to: URL(fileURLWithPath: "\(store.folder)/list.json"))
    check(store.load().isEmpty && files().contains { $0.contains("unreadable") }, "a damaged list is set aside, not overwritten")
    clipPrefs.set(false, forKey: Clipboard.setting); clipboard.update()
    board.releaseGlobally()
}
check(MainActor.assumeIsolated { keyCode(for: "v") } != nil, "finds V on this keyboard")
check(ScreenSharing.known, "this macOS says when the screen is shared")

// MARK: Installed apps list

MainActor.assumeIsolated {
    let library = AppsModel()
    @MainActor func order() -> [String] { library.sorted(bySize: true).map(\.name) }
    library.apps = [app("A", "a"), app("B", "b"), app("C", "c")]
    library.loading = true
    library.apps[2].bytes = 300; library.settle()
    check(order() == ["A", "B", "C"], "rows stay put while sizes load: \(order())")
    library.pointerOnList = true
    library.apps[0].bytes = 100; library.apps[1].bytes = 200
    library.loading = false; library.settle()
    check(order() == ["A", "B", "C"], "rows stay put under the pointer: \(order())")
    library.pointerOnList = false
    check(order() == ["C", "B", "A"], "largest first once the pointer leaves: \(order())")
    check(library.sorted(bySize: false).map(\.name) == ["A", "B", "C"], "by name is A to Z")
    library.loading = true
    library.apps = [app("A", "a"), app("B", "b"), app("New", "n")]; library.apps[2].bytes = 900; library.settle()
    check(order() == ["B", "A", "New"], "loading again keeps the order, new apps last: \(order())")
}

// MARK: Camera and microphone

check(CaptureUse(microphone: ["Zoom"], cameraOn: true).cameraText == "In use, probably by Zoom" && CaptureUse(cameraOn: true).cameraText == "In use", "the camera's app is only a guess")
check(CaptureUse(microphone: ["FaceTime", "Zoom"]).microphoneText == "In use by FaceTime and Zoom" && CaptureUse().cameraText == "Not in use", "who is listening")
check(CaptureUse(camera: .off).cameraText == "Turned off" && CaptureUse(cameraOn: true, camera: .off).cameraText == "In use", "a picture that was already running still shows as in use")
let profile = (try? CameraOffProfile.data()).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
check(profile?["PayloadIdentifier"] as? String == CameraOffProfile.identifier, "MacDoc removes the profile it made")
let restrictions = (profile?["PayloadContent"] as? [[String: Any]])?.first
check(restrictions?["PayloadType"] as? String == "com.apple.applicationaccess" && restrictions?["allowCamera"] as? Bool == false && profile?["PayloadRemovalDisallowed"] as? Bool == false, "the profile switches the camera off, and can be removed")
check(CameraMethod(rawValue: "quick") == .quick && CameraMethod(rawValue: "other") == nil, "an unknown way to switch the camera falls back to the quick one")
let dots = "11:32:04 ControlCenter Active activity attributions changed to [\"cam:com.apple.PhotoBooth\"]\n"
    + "11:32:14 ControlCenter Active activity attributions changed to [\"cam:com.apple.PhotoBooth\", \"mic:com.microsoft.teams2\", \"cam:com.microsoft.teams2\"]\n"
check(cameraUsers(inLog: dots) == ["com.apple.PhotoBooth", "com.microsoft.teams2"], "the newest line says who has the camera, not who only listens")
check(cameraUsers(inLog: dots + "11:33 Active activity attributions changed to []\n") == [] && cameraUsers(inLog: "Timestamp\n") == nil, "nobody has the camera, or the log doesn't say")
check(CaptureUse(cameraFound: false).cameraText == "No camera found", "MacDoc doesn't call a camera it can't see unused")
// A made-up settings name: the real one would switch this Mac's camera off.
let pretend = "local.macdoc.test.camera"
check(cameraSwitch(in: pretend) == .on, "nothing set means the camera is on")
check(turnCamera(on: false, in: pretend) && cameraSwitch(in: pretend) == .off, "the camera goes off")
check(turnCamera(on: true, in: pretend) && cameraSwitch(in: pretend) == .on, "and comes back on")
check(CFPreferencesCopyKeyList(pretend as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil, "leaving nothing behind")

// MARK: Menu bar items

let both = MenuBarItems(wanted: true, anyGauge: true, utilities: true)
check(both.gauges && both.utilities, "gauges and utilities each have an item")
check(!MenuBarItems(wanted: true, anyGauge: false, utilities: true).gauges, "no gauge chosen: one item for both")
check(MenuBarItems(wanted: true, anyGauge: false, utilities: false).gauges, "without utilities, MacDoc still has an item")
check(!MenuBarItems(wanted: false, anyGauge: true, utilities: false).gauges, "nothing when both are off")

// MARK: Volume per app

check(AppVolume().isNormal && !AppVolume(level: 0.5).isNormal && !AppVolume(muted: true).isNormal, "only a changed app is touched")
check(AppVolume().gain == 1 && AppVolume(level: 0.5).gain == 0.25 && AppVolume(level: 0.5, muted: true).gain == 0, "how loud a level is")
let speaker = SoundOutput(id: "speaker", name: "Speaker")
check(!AppVolume(output: speaker).isNormal && AppVolume(output: speaker).isFull && AppVolume(output: speaker).gain == 1, "a chosen output is a change, at full volume")
check(try! JSONDecoder().decode([String: SoundOutput].self, from: JSONEncoder().encode(["/A.app": speaker])) == ["/A.app": speaker], "a chosen output is remembered")
check(soundOutputs().values.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty }, "every output has a name")
check(soundApps().values.allSatisfy { !$0.processes.isEmpty && !$0.id.hasPrefix("/System/Library/") }, "apps, not macOS's own parts")

/// Reads once from a pipe into an output that was silent.
func heard(_ pipe: SoundPipe, _ count: Int, channels: Int = 2) -> [Float] {
    var output = [Float](repeating: 0, count: count * channels)
    pipe.read(into: &output, frames: count, channels: channels)
    return output
}
/// Left counts up from `from`, right is its negative.
func sound(_ from: Int, _ count: Int) -> [Float] { (from..<from + count).flatMap { [Float($0), -Float($0)] } }
let pipe = SoundPipe(gain: 1, cushion: 4, rate: 48000)
pipe.write(sound(1, 4), frames: 4, channels: 2)
check(heard(pipe, 4) == [Float](repeating: 0, count: 8), "silent until there's a little in reserve")
pipe.write(sound(5, 4), frames: 4, channels: 2)
check(heard(pipe, 4) == sound(1, 4), "at full volume the sound is unchanged")
check(heard(pipe, 4) == sound(5, 4) && heard(pipe, 4).allSatisfy { $0 == 0 }, "an empty pipe is silent, not a repeat")
pipe.write(sound(9, 12), frames: 12, channels: 2)
check(heard(pipe, 4) == sound(13, 4), "and goes on with the newest sound")
for start in stride(from: 21, to: 21 + 4000, by: 500) { pipe.write(sound(start, 500), frames: 500, channels: 2) }
check(heard(pipe, 4) == sound(4013, 4), "sound that piled up is skipped, so it stays in time")
let mono = SoundPipe(gain: 1, cushion: 0, rate: 48000)
mono.write([1, 2], frames: 2, channels: 1)
check(heard(mono, 2, channels: 4) == [1, 1, 0, 0, 2, 2, 0, 0], "one channel plays on both sides, and further channels stay silent")
mono.write([3, 5, 4, 6], frames: 2, channels: 2)
check(heard(mono, 2, channels: 1) == [4, 5], "a one-channel output gets both sides mixed")
let fading = SoundPipe(gain: 1, cushion: 0, rate: 48000)
fading.set(gain: 0)
fading.write([Float](repeating: 1, count: 1000), frames: 1000, channels: 1)
let fade = heard(fading, 1000, channels: 1)
check(fade[0] > 0.99 && zip(fade, fade.dropFirst()).allSatisfy { $0 >= $1 && $0 - $1 < 0.002 } && abs(fade[999]) < 0.001, "a new volume fades in, without a click")

// MARK: System values

let bootText = sh("sysctl -n kern.boottime").out   // "{ sec = 1766912345, usec = 0 } ..."
let bootSeconds = bootText.components(separatedBy: "sec = ").dropFirst().first.flatMap { Double($0.prefix { $0.isNumber }) } ?? 0
check(abs(daysSinceBoot() - (Date().timeIntervalSince1970 - bootSeconds) / 86400) < 0.001, "days since the Mac started")
let swapText = sh("sysctl -n vm.swapusage").out     // "total = 2048.00M  used = ..."
let swapTotal = swapText.components(separatedBy: "total = ").dropFirst().first.flatMap { Double($0.prefix { $0 != "M" }) } ?? -1
check(abs(Double(swapSpace().total) / 1_048_576 - swapTotal) < 1, "swap: \(swapText)")

// The apps to quit keep their places while their sizes change.
func candidate(_ id: String, _ memory: UInt64) -> BoostCandidate { BoostCandidate(app: usage(id, memory), lastUsed: nil, idle: false) }
let inPlace = inSameOrder([candidate("c", 9), candidate("new", 5), candidate("a", 4)], as: [candidate("a", 3), candidate("b", 2), candidate("c", 1)])
check(inPlace.map(\.id) == ["a", "c", "new"] && inPlace.map(\.app.memory) == [4, 9, 5], "same order, new sizes, closed apps gone, new ones last")

// Lists, a page at a time.
check(pageCount(82, size: 6) == 14 && pageCount(6, size: 6) == 1 && pageCount(0, size: 6) == 1, "how many pages")
check(pageRange(0, size: 6, count: 82) == 0..<6 && pageRange(13, size: 6, count: 82) == 78..<82, "first and last page")
check(pageRange(5, size: 6, count: 8) == 6..<8, "a list that got shorter shows its last page")
check(pageRange(0, size: 6, count: 0).isEmpty, "an empty list")

// The processor's graph starts from what the menu bar says now, not from MacDoc's own work of opening the page.
MainActor.assumeIsolated {
    SystemStats.shared.cpu = 18
    let monitor = SystemMonitor()
    monitor.start()
    check(monitor.cpu == 0.18 && monitor.cpuHistory.map(\.value) == [0.18, 0.18], "graph starts at the current share: \(monitor.cpuHistory.map(\.value))")
    monitor.stop()
}

try? FileManager.default.removeItem(atPath: root)
print(failures == 0 ? "All checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
