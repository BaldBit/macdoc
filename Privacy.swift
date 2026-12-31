// Who uses the camera and microphone right now, which apps may, and taking that back.
// macOS has no way to block one app from outside: MacDoc clears the app's permission with
// macOS's own tccutil, so the app has to ask you again.

import AppKit
import CoreAudio
import CoreMediaIO

enum CaptureKind: String, CaseIterable {
    case camera = "Camera", microphone = "Microphone"

    var symbol: String { self == .camera ? "video.fill" : "mic.fill" }
    var usageKey: String { self == .camera ? "NSCameraUsageDescription" : "NSMicrophoneUsageDescription" }

    func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_\(rawValue)")!)
    }
}

/// "camera", "microphone" or "camera and microphone".
func captureText(_ kinds: Set<CaptureKind>) -> String {
    CaptureKind.allCases.filter(kinds.contains).map { $0.rawValue.lowercased() }.joined(separator: " and ")
}

// MARK: - In use now

struct CaptureUse: Equatable {
    /// Apps recording sound, A to Z.
    var microphone: [String] = []
    var cameraOn = false
    var camera = CameraSwitch.on
    var cameraFound = true

    /// macOS says that a camera is on, but not for whom. An app that is also listening is a good guess.
    var cameraText: String {
        // Switching it off doesn't end a picture that's already running.
        guard cameraOn else { return camera != .on ? "Turned off" : cameraFound ? "Not in use" : "No camera found" }
        return microphone.isEmpty ? "In use" : "In use, probably by \(microphone.formatted(.list(type: .or)))"
    }
    var microphoneText: String { microphone.isEmpty ? "Not in use" : "In use by \(microphone.formatted(.list(type: .and)))" }
}

/// Reads macOS's own status, which needs no permission and never turns either of them on.
func captureUse() -> CaptureUse {
    let cameras = cameraStatus()
    return CaptureUse(microphone: microphoneUsers(), cameraOn: cameras.on, camera: cameraSwitch(), cameraFound: cameras.found)
}

private func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

private func microphoneUsers() -> [String] {
    var list = audioAddress(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return [] }
    var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &processes) == noErr else { return [] }

    func number(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = audioAddress(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr ? value : 0
    }
    var names: Set<String> = []
    for process in processes where number(process, kAudioProcessPropertyIsRunningInput) == 1 {
        let pid = pid_t(bitPattern: number(process, kAudioProcessPropertyPID))
        // A web page records through a macOS helper, and a command through its terminal: name the app behind it.
        guard pid > 0, let path = programPath(responsiblePid?(pid) ?? pid) ?? programPath(pid) else { continue }
        // Always listening for "Siri". macOS shows no orange dot for it either.
        if path.contains("/CoreSpeech.framework/") { continue }
        names.insert(owner(of: path).name)
    }
    return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

private func programPath(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4096)
    return pid > 0 && proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
}

private func cameraStatus() -> (found: Bool, on: Bool) {
    var list = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                         mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                         mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    let system = CMIOObjectID(kCMIOObjectSystemObject)
    var size: UInt32 = 0, used: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(system, &list, 0, nil, &size) == 0 else { return (false, false) }
    var cameras = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
    guard CMIOObjectGetPropertyData(system, &list, 0, nil, size, &used, &cameras) == 0 else { return (false, false) }
    let on = cameras.contains { camera in
        var running = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
        var on: UInt32 = 0
        return CMIOObjectGetPropertyData(camera, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &on) == 0 && on != 0
    }
    return (!cameras.isEmpty, on)
}

/// The bundle IDs in the newest of the lines Control Center logs for its green and orange dots, or nil without one.
func cameraUsers(inLog log: String) -> [String]? {
    guard let line = log.split(separator: "\n").last(where: { $0.contains("Active activity attributions changed to [") }) else { return nil }
    let ids = line.split(separator: "\"").filter { $0.hasPrefix("cam:") }.map { String($0.dropFirst(4)) }
    return Set(ids).sorted()
}

/// Who has the camera now, as far as the log of that time tells. Takes seconds, longer the further back it looks.
func cameraUsers(lastMinutes: Int) -> [String]? {
    cameraUsers(inLog: sh("""
    /usr/bin/log show --last \(lastMinutes)m --style compact --predicate 'process == "ControlCenter" AND \
    subsystem == "com.apple.controlcenter" AND category == "sensor-indicators" AND \
    eventMessage BEGINSWITH "Active activity attributions changed to"' 2>/dev/null
    """).out)
}

// MARK: - Who may

struct CaptureApp: Identifiable, Equatable {
    let path: String
    let name: String
    /// Nil for a command-line program, which only System Settings can switch off.
    let bundleID: String?
    var kinds: Set<CaptureKind>
    var id: String { path }
}

/// The apps to show, and whether they are known to have access (`certain`) or only able to ask for it.
struct CaptureAccess: Equatable {
    var apps: [CaptureApp] = []
    var certain = false
}

let permissionsFile = "\(home)/Library/Application Support/com.apple.TCC/TCC.db"

/// What was allowed, from macOS's own list: readable with Full Disk Access up to macOS 26.
/// From macOS 27 on no app can read it, so nil.
func allowedClients(_ file: String = permissionsFile) -> [(client: String, isPath: Bool, kind: CaptureKind)]? {
    guard FileManager.default.isReadableFile(atPath: file) else { return nil }
    // 2 is allowed, 3 is allowed in part. A client is an identifier (0) or a program's path (1).
    let query = "select service, client_type, client from access where auth_value in (2, 3) and service in ('kTCCServiceCamera', 'kTCCServiceMicrophone')"
    let result = sh("sqlite3 -readonly -separator '|' \(q(file)) \(q(query))")
    guard result.code == 0 else { return nil }
    return result.out.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return nil }
        return (parts[2], parts[1] == "1", parts[0] == "kTCCServiceCamera" ? .camera : .microphone)
    }
}

func captureAccess() -> CaptureAccess {
    var found: [String: CaptureApp] = [:]
    func add(_ path: String, _ name: String, _ bundleID: String?, _ kinds: Set<CaptureKind>) {
        found[path, default: CaptureApp(path: path, name: name, bundleID: bundleID, kinds: [])].kinds.formUnion(kinds)
    }
    let allowed = allowedClients()
    if let allowed {
        for (client, isPath, kind) in allowed {
            if isPath {
                // Kept apart from an app of the same path: its permission is under the path, not the identifier.
                if FileManager.default.fileExists(atPath: client) { add(client, (client as NSString).lastPathComponent, nil, [kind]) }
            } else if let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client)?.path {
                add(path, owner(of: path + "/").name, client, [kind])
            }   // an app that's gone can't use anything
        }
    } else {
        // An app must say in its Info.plist why it wants them, or macOS won't let it ask.
        for app in installedApps() where canUninstall(app) {
            let info = Bundle(path: app.path)?.infoDictionary ?? [:]
            let kinds = Set(CaptureKind.allCases.filter { info[$0.usageKey] != nil })
            if !kinds.isEmpty { add(app.path, app.name, app.bundleID, kinds) }
        }
    }
    return CaptureAccess(apps: found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                         certain: allowed != nil)
}

// MARK: - Taking it back

/// Nil unless it names one app: without an identifier, tccutil clears the permission of every app.
func resetCommand(_ kind: CaptureKind, bundleID: String) -> String? {
    guard bundleID.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else { return nil }
    return "/usr/bin/tccutil reset \(kind.rawValue) \(q(bundleID))"
}

/// Clears the permissions and returns those macOS wouldn't clear.
func removeAccess(_ kinds: Set<CaptureKind>, bundleID: String) -> Set<CaptureKind> {
    kinds.filter { kind in resetCommand(kind, bundleID: bundleID).map { sh($0).code != 0 } ?? true }
}

// MARK: - The camera off for every app

/// Whether macOS gives apps a camera at all. `locked` is off by a profile, which only System Settings can remove.
enum CameraSwitch { case on, off, locked }

/// The setting that macOS's camera code reads in every app, each time the app wants to start a camera. The "allow
/// camera" restriction of a profile sets the same one. Apple doesn't document it, so the state is always read back.
let cameraSettings = "com.apple.coremediaio.support"
private let cameraAllowedKey = "Device Access Allowed" as CFString

func cameraSwitch(in domain: String = cameraSettings) -> CameraSwitch {
    CFPreferencesAppSynchronize(domain as CFString)
    guard CFPreferencesCopyAppValue(cameraAllowedKey, domain as CFString) as? Bool == false else { return .on }
    return CFPreferencesAppValueIsForced(cameraAllowedKey, domain as CFString) ? .locked : .off
}

/// Needs no password, and holds for this user until it's switched back, also without MacDoc.
/// Says whether macOS now has it that way.
func turnCamera(on: Bool, in domain: String = cameraSettings) -> Bool {
    CFPreferencesSetValue(cameraAllowedKey, on ? nil : kCFBooleanFalse, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    return (cameraSwitch(in: domain) == .on) == on
}

/// Tells open apps that the camera is back: without it, one opened while it was off goes on finding none.
/// Apps look again when any of macOS's camera parts registers anew, so this restarts the one for using an iPhone
/// as a webcam. It runs as you, macOS starts it again at once, and nothing needs it while the camera was off.
/// Restarting the built-in camera's own service instead makes every open app lose the camera until it's reopened.
func announceCamera() -> Bool {
    sh("""
    /usr/bin/pkill -U $(/usr/bin/id -u) -x ContinuityCaptureAgent; /bin/sleep 0.5
    /bin/launchctl kickstart gui/$(/usr/bin/id -u)/com.apple.cmio.ContinuityCaptureAgent
    """).code == 0
}

/// How "Turn camera off" does it. Chosen in Settings, and used from the next time on.
enum CameraMethod: String, CaseIterable {
    case quick, profile
    static let setting = "cameraMethod"
    static var chosen: CameraMethod { UserDefaults.standard.string(forKey: setting).flatMap(CameraMethod.init) ?? .quick }

    var title: String { self == .quick ? "Quick switch" : "Profile" }
    var detail: String {
        switch self {
        case .quick: "One click, no password. Another program could switch it back."
        case .profile: "Stricter. Needs an administrator's password each time."
        }
    }
}

/// macOS's own "allow camera" restriction, in a profile that you install and remove in System Settings.
enum CameraOffProfile {
    static let name = "Camera Off (MacDoc)", identifier = "local.diskhelper.camera-off"
    /// Set once MacDoc has handed its profile over, until the camera is on again. macOS doesn't say whose profile
    /// keeps it off, and nobody should type a password to remove one that isn't MacDoc's.
    static let offeredKey = "cameraProfileOffered"
    /// macOS drops a profile that wasn't installed by then.
    static let offerLasts: TimeInterval = 8 * 60

    /// The identifiers never change, so installing it twice replaces it instead of adding another.
    static func data() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadScope": "System",
            "PayloadIdentifier": identifier, "PayloadUUID": "9DB09366-AADD-437A-AF95-B47AC1340BD5",
            "PayloadDisplayName": name,
            "PayloadDescription": "Switches the camera off for every app. Remove this profile to switch it back on.",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [[
                "PayloadType": "com.apple.applicationaccess", "PayloadVersion": 1,
                "PayloadIdentifier": "local.diskhelper.camera-off.restrictions", "PayloadUUID": "E596234C-4C55-4F48-997A-6649DF19ED0B",
                "allowCamera": false,
            ] as [String: Any]],
        ] as [String: Any], format: .xml, options: 0)
    }

    /// Hands the profile to macOS, and shows the page where it waits for you to install it.
    @MainActor static func offer() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Camera Off.mobileconfig")
        try data().write(to: file, options: .atomic)
        _ = try await NSWorkspace.shared.open(file, configuration: NSWorkspace.OpenConfiguration())
        try? await Task.sleep(for: .seconds(1))
        openSettings()
    }

    enum Removal { case removed, cancelled, failed }

    /// Only removes MacDoc's own profile. macOS asks for the password itself, so MacDoc never sees it.
    static func remove() -> Removal {
        let command = "/usr/bin/profiles remove -identifier \(identifier) -forced"
        let prompt = "MacDoc wants to remove the profile that keeps your camera off."
        let result = sh("/usr/bin/osascript -e \(q("do shell script \"\(command)\" with prompt \"\(prompt)\" with administrator privileges")) 2>&1")
        if result.out.contains("(-128)") { return .cancelled }
        // The camera's setting follows a moment after the profile is gone.
        for _ in 0..<20 {
            if cameraSwitch() != .locked { return .removed }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return .failed
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")!)
    }
}
