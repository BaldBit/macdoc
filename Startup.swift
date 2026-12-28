// Background items that start by themselves: the launch agents and daemons apps install.
// Items added through System Settings › Login Items can only be listed by an administrator,
// so MacDoc links there for those.

import Foundation

struct StartupItem: Identifiable, Equatable {
    let path: String
    let label: String
    let program: String
    /// When it runs, in plain words.
    let runs: String
    /// Runs as the whole Mac's, not yours: only an administrator can switch it.
    let isDaemon: Bool
    var enabled: Bool
    var running: Bool
    var missing: Bool
    var id: String { path }

    /// The app it belongs to, when its program lives inside one.
    var appPath: String? { program.range(of: ".app/").map { String(program[..<$0.lowerBound]) + ".app" } }
    var name: String {
        appPath.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") } ?? label
    }
}

func readStartupItem(_ path: String, isDaemon: Bool, disabled: Set<String>, running: Set<String>) -> StartupItem? {
    guard let plist = NSDictionary(contentsOfFile: path) as? [String: Any], let label = plist["Label"] as? String else { return nil }
    let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first ?? ""
    let keepAlive = plist["KeepAlive"].map { ($0 as? Bool) ?? true } ?? false
    let runs = keepAlive ? "Always running"
        : plist["RunAtLoad"] as? Bool == true ? (isDaemon ? "When the Mac starts" : "When you log in")
        : plist["StartInterval"] != nil || plist["StartCalendarInterval"] != nil ? "On a schedule" : "When something needs it"
    let off = disabled.contains(label) || (!isDaemon && plist["Disabled"] as? Bool == true)
    return StartupItem(path: path, label: label, program: program, runs: runs, isDaemon: isDaemon, enabled: !off,
                       running: running.contains(label),
                       missing: program.hasPrefix("/") && !isProtected(program) && !FileManager.default.fileExists(atPath: program))
}

/// Labels switched off, from lines like `"com.maker.agent" => disabled` (older macOS: `=> true`).
func parseDisabled(_ text: String) -> Set<String> {
    Set(text.split(separator: "\n").compactMap { line in
        let parts = line.components(separatedBy: "\" => ")
        guard parts.count == 2, parts[1].hasPrefix("disabled") || parts[1].hasPrefix("true"),
              let start = parts[0].firstIndex(of: "\"") else { return nil }
        return String(parts[0][parts[0].index(after: start)...])
    })
}

/// Labels with a process now, from `launchctl list` (process id, last exit code, label).
func parseRunning(_ text: String) -> Set<String> {
    Set(text.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: "\t")
        return parts.count == 3 && Int(parts[0]) != nil ? String(parts[2]) : nil
    })
}

func startupItems() -> [StartupItem] {
    let disabled = parseDisabled(sh("launchctl print-disabled gui/\(getuid())").out)
    let disabledDaemons = parseDisabled(sh("launchctl print-disabled system").out)
    let running = parseRunning(sh("launchctl list").out)
    var items: [StartupItem] = []
    for (folder, daemon) in [("\(home)/Library/LaunchAgents", false), ("/Library/LaunchAgents", false), ("/Library/LaunchDaemons", true)] {
        for file in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []) where file.hasSuffix(".plist") {
            if let item = readStartupItem("\(folder)/\(file)", isDaemon: daemon, disabled: daemon ? disabledDaemons : disabled, running: running),
               !item.label.hasPrefix("com.apple.") { items.append(item) }
        }
    }
    return items.sorted { ($0.isDaemon ? 1 : 0, $0.name.lowercased()) < ($1.isDaemon ? 1 : 0, $1.name.lowercased()) }
}

/// Switches an item on or off, now and at every login. The item's file stays where it is, so this
/// can always be undone. Returns what went wrong, or nil.
func setStartup(_ item: StartupItem, on: Bool) -> String? {
    guard !item.isDaemon else { return "Only an administrator can change this one." }
    let domain = "gui/\(getuid())", service = q("\(domain)/\(item.label)")
    if on {
        let r = sh("launchctl enable \(service)")
        guard r.code == 0 else { return r.out }
        // It may still be loaded; what matters is that it ends up loaded.
        let load = sh("launchctl bootstrap \(domain) \(q(item.path))")
        return sh("launchctl print \(service)").code == 0 ? nil : load.out
    }
    let r = sh("launchctl disable \(service)")
    guard r.code == 0 else { return r.out }
    // Stopping takes a moment; an item that wasn't loaded has nothing to stop.
    let stop = sh("launchctl bootout \(service)")
    for _ in 0..<20 where sh("launchctl print \(service)").code == 0 { usleep(100_000) }
    return sh("launchctl print \(service)").code == 0 ? "It's off from the next login, but is still running now. \(stop.out)" : nil
}
