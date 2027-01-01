// The volume and the output of one app at a time. macOS has no setting for them: MacDoc takes over the app's sound with
// a Core Audio process tap, which silences the app itself, and plays it at the chosen level on the chosen output, or
// on the one the app was using. Only apps with such a choice are tapped, and only while they play. The sound is never kept or sent.
// macOS undoes a tap when the program that made it ends, so sound is back to normal even after a crash.

import AppKit
import CoreAudio
import SwiftUI
import Synchronization

/// A speaker or headphones. Known by its identifier, as its number changes each time it connects.
struct SoundOutput: Identifiable, Hashable, Codable {
    let id: String
    let name: String
}

struct AppVolume: Equatable {
    var level = 1.0
    var muted = false
    /// Nil for the one macOS or the app uses.
    var output: SoundOutput?
    var isFull: Bool { level >= 1 && !muted }
    var isNormal: Bool { isFull && output == nil }
    /// Ears hear loudness in ratios: squared, half way sounds about half as loud.
    var gain: Float { muted ? 0 : Float(level * level) }
}

struct SoundApp: Identifiable, Equatable {
    let id: String      // the app's path
    let name: String
    /// A browser plays through helper processes, so one app can have several.
    var processes: Set<AudioObjectID> = []
    var playing = false
    var device: AudioObjectID?
}

// MARK: - Core Audio's readings

private let audioSystem = AudioObjectID(kAudioObjectSystemObject)

private func audioValue<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
    var address = audioAddress(selector), value = fallback, size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) }
    return status == noErr ? value : fallback
}

private func audioObjects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
    var address = audioAddress(selector), size: UInt32 = 0
    address.mScope = scope
    guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var found = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &found) == noErr else { return [] }
    return Array(found.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
}

private func outputDevice() -> AudioObjectID { audioValue(audioSystem, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) }
private func sampleRate(_ device: AudioObjectID) -> Double { audioValue(device, kAudioDevicePropertyNominalSampleRate, 0.0) }

private func audioText(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    audioValue(object, selector, nil as Unmanaged<CFString>?)?.takeRetainedValue() as String?
}

/// The outputs that macOS offers in its own sound menu, by what they're connected as now.
func soundOutputs() -> [AudioObjectID: SoundOutput] {
    var found: [AudioObjectID: SoundOutput] = [:]
    for device in audioObjects(audioSystem, kAudioHardwarePropertyDevices) {
        var address = audioAddress(kAudioDevicePropertyDeviceCanBeDefaultDevice), can: UInt32 = 0, size: UInt32 = 4
        address.mScope = kAudioObjectPropertyScopeOutput
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &can) == noErr, can == 1,
              !audioObjects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty,
              let id = audioText(device, kAudioDevicePropertyDeviceUID), let name = audioText(device, kAudioObjectPropertyName) else { continue }
        found[device] = SoundOutput(id: id, name: name)
    }
    return found
}

/// Every open app that can play sound, by its path.
func soundApps() -> [String: SoundApp] {
    let devices = Set(audioObjects(audioSystem, kAudioHardwarePropertyDevices))
    var found: [String: SoundApp] = [:]
    for process in audioObjects(audioSystem, kAudioHardwarePropertyProcessObjectList) {
        let pid = audioValue(process, kAudioProcessPropertyPID, pid_t(0))
        guard pid > 0, pid != getpid(), let path = programPath(responsiblePid?(pid) ?? pid) ?? programPath(pid) else { continue }
        let app = owner(of: path)
        guard app.isApp, !app.key.hasPrefix("/System/Library/") else { continue }
        found[app.key, default: SoundApp(id: app.key, name: app.name)].processes.insert(process)
        if audioValue(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1 {
            found[app.key]!.playing = true
            // A call can play through a device only its own app sees; that one ends at the usual output.
            let device = audioObjects(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput).first(where: devices.contains)
            found[app.key]!.device = found[app.key]!.device ?? device
        }
    }
    return found
}

// MARK: - Permission

enum SoundAccess {
    case allowed, refused, notAsked, unknown

    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    /// Asked by name because it isn't in Apple's headers. Without knowing, a refused app would just go silent.
    static var now: SoundAccess {
        guard let found = dlsym(library, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(found, to: (@convention(c) (CFString, CFDictionary?) -> Int32).self)(service, nil) {
        case 0: return .allowed
        case 1: return .refused
        default: return .notAsked
        }
    }

    /// Shows macOS's question, before any app's sound is touched.
    static func ask() async -> Bool {
        guard let found = dlsym(library, "TCCAccessRequest") else { return true }
        let request = unsafeBitCast(found, to: (@convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void).self)
        return await withCheckedContinuation { done in request(service, nil) { done.resume(returning: $0) } }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture")!)
    }
}

// MARK: - The sound's way through MacDoc

/// Stereo sound on its way from an app to the output, held for a few thousandths of a second. One thread writes, one
/// reads, and neither ever waits: both belong to Core Audio, which drops sound when it's kept waiting.
final class SoundPipe {
    private static let size = 1 << 14   // frames, a power of two
    private let frames = UnsafeMutablePointer<Float>.allocate(capacity: size * 2)
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0)
    private let wanted: Atomic<UInt32>
    /// Frames kept back, so that a write that comes a little late isn't heard.
    private let cushion: Int
    private var gain: Float, filling = true
    private let step: Float

    init(gain: Float, cushion: Int, rate: Double) {
        frames.initialize(repeating: 0, count: Self.size * 2)
        wanted = Atomic(gain.bitPattern)
        (self.gain, self.cushion) = (gain, cushion)
        step = Float(1 / (0.02 * max(rate, 1)))   // a jump would click
    }
    deinit { frames.deallocate() }

    func set(gain: Float) { wanted.store(gain.bitPattern, ordering: .relaxed) }

    func write(_ source: UnsafePointer<Float>, frames count: Int, channels: Int) {
        let start = written.load(ordering: .relaxed), count = min(count, Self.size / 2)
        for i in 0..<count {
            let at = ((start + i) & (Self.size - 1)) * 2
            frames[at] = source[i * channels]
            frames[at + 1] = source[i * channels + min(1, channels - 1)]
        }
        written.store(start + count, ordering: .releasing)
    }

    /// Leaves the output as it is, which is silent, until there is enough.
    func read(into output: UnsafeMutablePointer<Float>, frames count: Int, channels: Int) {
        let end = written.load(ordering: .acquiring)
        var start = taken.load(ordering: .relaxed)
        let ready = end - start, wish = count + cushion
        if filling ? ready < wish : ready < count { filling = true; return }
        // Starting, or the output paused for a moment: go on with the newest, or the delay would stay.
        if filling || ready > wish + 1024 { start = end - wish }
        filling = false
        let goal = Float(bitPattern: wanted.load(ordering: .relaxed))
        for i in 0..<count {
            gain += max(-step, min(step, goal - gain))
            let at = ((start + i) & (Self.size - 1)) * 2
            if channels == 1 { output[i] = (frames[at] + frames[at + 1]) / 2 * gain; continue }
            output[i * channels] = frames[at] * gain
            output[i * channels + 1] = frames[at + 1] * gain
        }
        taken.store(start + count, ordering: .releasing)
    }
}

/// Keeps the microphone of a device that has both, such as a USB headset, off: macOS would open it with the output.
/// False if it can't.
func playOnly(_ device: AudioObjectID, _ proc: @escaping AudioDeviceIOProcID) -> Bool {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return false }
    let streams = Int(size) / MemoryLayout<AudioObjectID>.size
    guard streams > 0 else { return true }
    // The struct ends in one flag per stream; left at zero, the stream stays off.
    let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
    let usage = UnsafeMutableRawPointer.allocate(byteCount: max(flags + streams * 4, MemoryLayout<AudioHardwareIOProcStreamUsage>.size), alignment: 8)
    defer { usage.deallocate() }
    usage.initializeMemory(as: UInt8.self, repeating: 0, count: max(flags + streams * 4, MemoryLayout<AudioHardwareIOProcStreamUsage>.size))
    let head = usage.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
    head.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
    head.pointee.mNumberStreams = UInt32(streams)
    address.mSelector = kAudioDevicePropertyIOProcStreamUsage
    return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(flags + streams * 4), usage) == noErr
}

/// One app's tap and its way to the output. Used on VolumeEngine's queue only.
private final class AppRoute {
    let app: SoundApp, device: AudioObjectID, rate: Double
    private var pipe: SoundPipe!
    private var tap = AudioObjectID(0), source = AudioObjectID(0)
    private var input: AudioDeviceIOProcID?, output: AudioDeviceIOProcID?
    private var running = false
    private let queue: DispatchQueue
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    /// Nil if macOS won't: then nothing is left behind, and the app plays as usual.
    init?(_ app: SoundApp, device: AudioObjectID, gain: Float, queue: DispatchQueue, changed: @escaping () -> Void) {
        (self.app, self.device, self.queue, rate) = (app, device, queue, sampleRate(device))
        guard rate > 0, open(gain: gain) else { close(); return nil }
        for process in app.processes {
            for selector in [kAudioProcessPropertyIsRunning, kAudioProcessPropertyIsRunningOutput] { listen(process, audioAddress(selector), changed) }
            var devices = audioAddress(kAudioProcessPropertyDevices)
            devices.mScope = kAudioObjectPropertyScopeOutput
            listen(process, devices, changed)
        }
        listen(device, audioAddress(kAudioDevicePropertyNominalSampleRate), changed)
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ changed: @escaping () -> Void) {
        var address = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr { listeners.append((object, address, block)) }
    }

    private func open(gain: Float) -> Bool {
        let description = CATapDescription(stereoMixdownOfProcesses: Array(app.processes))
        description.name = "MacDoc"
        description.isPrivate = true
        description.muteBehavior = .muted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return false }
        // Only the tap is in here. With the output in it too, macOS would hold the sound back by the output's own delay,
        // a quarter of a second on a Bluetooth speaker.
        guard AudioHardwareCreateAggregateDevice([
            kAudioAggregateDeviceNameKey: "MacDoc", kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ] as [String: Any] as CFDictionary, &source) == noErr else { return false }

        // Both at the output's rate, or the pipe runs over or dry. The change takes a moment.
        var rate = rate, address = audioAddress(kAudioDevicePropertyNominalSampleRate)
        if sampleRate(source) != rate {
            AudioObjectSetPropertyData(source, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &rate)
            for _ in 0..<50 where sampleRate(source) != rate { usleep(10_000) }
            guard sampleRate(source) == rate else { return false }
        }
        // Small steps, as each one is heard later.
        var step: UInt32 = 256
        address = audioAddress(kAudioDevicePropertyBufferFrameSize)
        for object in [source, device] { AudioObjectSetPropertyData(object, &address, 0, nil, 4, &step) }
        let steps = [source, device].map { audioValue($0, kAudioDevicePropertyBufferFrameSize, UInt32(512)) }
        pipe = SoundPipe(gain: gain, cushion: Int(steps.max()!), rate: rate)

        let pipe = Unmanaged.passUnretained(pipe!).toOpaque()   // lives until close() has ended both
        guard AudioDeviceCreateIOProcID(source, { _, _, buffers, _, _, _, pipe in
            guard let sound = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers)).first,
                  let data = sound.mData, sound.mNumberChannels > 0 else { return noErr }
            let channels = Int(sound.mNumberChannels)
            Unmanaged<SoundPipe>.fromOpaque(pipe!).takeUnretainedValue()
                .write(data.assumingMemoryBound(to: Float.self), frames: Int(sound.mDataByteSize) / 4 / channels, channels: channels)
            return noErr
        }, pipe, &input) == noErr else { return false }
        return AudioDeviceCreateIOProcID(device, { _, _, _, _, buffers, _, pipe in
            guard let sound = UnsafeMutableAudioBufferListPointer(buffers).first,
                  let data = sound.mData, sound.mNumberChannels > 0 else { return noErr }
            let channels = Int(sound.mNumberChannels)
            Unmanaged<SoundPipe>.fromOpaque(pipe!).takeUnretainedValue()
                .read(into: data.assumingMemoryBound(to: Float.self), frames: Int(sound.mDataByteSize) / 4 / channels, channels: channels)
            return noErr
        }, pipe, &output) == noErr && playOnly(device, output!)
    }

    func set(gain: Float) { pipe.set(gain: gain) }

    /// Off while the app is paused: that keeps the Mac able to sleep, and macOS's purple dot away.
    func run(_ on: Bool) -> Bool {
        guard on != running else { return true }
        running = on
        guard on else { AudioDeviceStop(device, output); AudioDeviceStop(source, input); return true }
        return AudioDeviceStart(source, input) == noErr && AudioDeviceStart(device, output) == noErr
    }

    func close() {
        for (object, address, block) in listeners { var address = address; AudioObjectRemovePropertyListenerBlock(object, &address, queue, block) }
        listeners = []
        if let output { AudioDeviceStop(device, output); AudioDeviceDestroyIOProcID(device, output) }
        if let input { AudioDeviceStop(source, input); AudioDeviceDestroyIOProcID(source, input) }
        if source != 0 { AudioHardwareDestroyAggregateDevice(source) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        (output, input, source, tap) = (nil, nil, 0, 0)
    }
}

/// Keeps the taps in step with the chosen volumes and outputs, and with what apps and speakers do. Works on a queue of its own:
/// macOS can take its time, and holds a thread that starts a tap until you've answered its question.
private final class VolumeEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacDoc volume")
    private var volumes: [String: AppVolume] = [:]
    private var routes: [String: AppRoute] = [:]
    private var watching = false, waiting = false, retries = 0
    var failed: (@Sendable (Set<String>) -> Void)?

    func now() async -> (apps: [String: SoundApp], outputs: Set<SoundOutput>) {
        await withCheckedContinuation { done in queue.async { done.resume(returning: (soundApps(), Set(soundOutputs().values))) } }
    }

    func apply(_ new: [String: AppVolume]) {
        queue.async { [self] in
            let moved = Set(volumes.keys).union(new.keys).contains { volumes[$0]?.output != new[$0]?.output }
            (volumes, retries) = (new, 0)
            for (id, route) in routes { route.set(gain: (new[id] ?? AppVolume()).gain) }
            // An app back at normal keeps its tap for a second, so that dragging past the end isn't heard.
            if moved || new.keys.contains(where: { routes[$0] == nil }) { sync() }
            if routes.keys.contains(where: { new[$0] == nil }) { queue.asyncAfter(deadline: .now() + 1) { self.sync() } }
        }
    }

    private func watch() {
        guard !watching else { return }
        watching = true
        var list = audioAddress(kAudioHardwarePropertyProcessObjectList), restarted = audioAddress(kAudioHardwarePropertyServiceRestarted)
        AudioObjectAddPropertyListenerBlock(audioSystem, &list, queue) { [weak self] _, _ in self?.changed() }
        // A chosen speaker that goes or comes back.
        var devices = audioAddress(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(audioSystem, &devices, queue) { [weak self] _, _ in self?.retries = 0; self?.changed() }
        AudioObjectAddPropertyListenerBlock(audioSystem, &restarted, queue) { [weak self] _, _ in
            // Nothing made before is valid any more.
            self?.routes.values.forEach { $0.close() }
            self?.routes = [:]
            self?.changed()
        }
    }

    /// Changes come in bursts.
    private func changed() {
        guard !waiting else { return }
        waiting = true
        queue.asyncAfter(deadline: .now() + 0.02) { [self] in waiting = false; sync() }
    }

    private func sync() {
        if !volumes.isEmpty { watch() }
        guard !volumes.isEmpty || !routes.isEmpty else { return }
        let apps = soundApps()
        let outputs = volumes.values.contains { $0.output != nil } ? soundOutputs() : [:]
        var refused: Set<String> = []
        for id in Set(volumes.keys).union(routes.keys) {
            let old = routes[id]
            guard let volume = volumes[id], let app = apps[id] else { old?.close(); routes[id] = nil; continue }
            // While the chosen one isn't connected, the app plays where it would without MacDoc.
            let chosen = volume.output.flatMap { output in outputs.first { $0.value.id == output.id }?.key }
            guard chosen != nil || !volume.isFull else { old?.close(); routes[id] = nil; continue }
            let device = chosen ?? app.device ?? old.map(\.device).flatMap { sampleRate($0) > 0 ? $0 : nil } ?? outputDevice()
            if old == nil || old!.app.processes != app.processes || old!.device != device || old!.rate != sampleRate(device) {
                // The new one first: in between, the app would be heard at full volume.
                routes[id] = AppRoute(app, device: device, gain: volume.gain, queue: queue) { [weak self] in self?.changed() }
                old?.close()
            }
            if let route = routes[id], !route.run(app.playing) { route.close(); routes[id] = nil }
            if routes[id] == nil { refused.insert(id) }
        }
        failed?(refused)
        // A speaker that has just connected can need a moment.
        if !refused.isEmpty, retries < 3 { retries += 1; queue.asyncAfter(deadline: .now() + 1) { self.sync() } }
    }
}

// MARK: - For the views

@MainActor
final class VolumeMixer: ObservableObject {
    static let shared = VolumeMixer()
    /// Playing now, or at another volume than normal, A to Z.
    @Published private(set) var apps: [SoundApp] = []
    /// Only those that aren't normal, also while the app is closed. Levels are kept until MacDoc quits, outputs for good.
    @Published private(set) var volumes: [String: AppVolume] = [:]
    @Published private(set) var refused = false
    /// The apps macOS wouldn't let MacDoc change.
    @Published private(set) var failed: Set<String> = []
    /// Connected now, A to Z.
    @Published private(set) var outputs: [SoundOutput] = []
    private let engine = VolumeEngine()
    private static let saved = "appOutputs"
    private var asking = false

    private init() {
        engine.failed = { apps in Task { @MainActor in if VolumeMixer.shared.failed != apps { VolumeMixer.shared.failed = apps } } }
    }

    /// Takes up the outputs chosen before. Never asks for the permission: that's for when you change something.
    func start() {
        guard volumes.isEmpty, let data = UserDefaults.standard.data(forKey: Self.saved),
              let chosen = try? JSONDecoder().decode([String: SoundOutput].self, from: data), !chosen.isEmpty,
              SoundAccess.now == .allowed else { return }
        volumes = chosen.mapValues { AppVolume(output: $0) }
        engine.apply(volumes)
    }

    private func save() {
        let chosen = volumes.compactMapValues(\.output)
        UserDefaults.standard.set(chosen.isEmpty ? nil : try? JSONEncoder().encode(chosen), forKey: Self.saved)
    }

    /// Runs while the list is on screen.
    func watch() async {
        while !Task.isCancelled {
            let found = await engine.now()
            let speakers = found.outputs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if speakers != outputs { outputs = speakers }
            let now = found.apps.values.filter { $0.playing || volumes[$0.id] != nil }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if now != apps { withAnimation(.snappy) { apps = now } }
            let access = SoundAccess.now
            if refused, access == .allowed { refused = false }
            // Taken back in System Settings: a tap would go on, but silent.
            if access == .refused, !volumes.isEmpty, !asking { refuse() }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func volume(_ app: SoundApp) -> AppVolume { volumes[app.id] ?? AppVolume() }

    func set(_ volume: AppVolume, for app: SoundApp) {
        let moved = volumes[app.id]?.output != volume.output
        volumes[app.id] = volume.isNormal ? nil : volume
        if moved { save() }
        guard !asking else { return }   // the answer applies what's chosen by then
        switch SoundAccess.now {
        case .allowed, .unknown: refused = false; engine.apply(volumes)
        case .refused: refuse()
        case .notAsked:
            guard !volumes.isEmpty else { return }
            asking = true
            Task {
                let allowed = await SoundAccess.ask()
                asking = false
                if allowed { engine.apply(volumes) } else { refuse() }
            }
        }
    }

    private func refuse() {
        (refused, volumes) = (true, [:])
        save()
        engine.apply(volumes)
    }
}

/// The apps that play sound, each with its volume and its output. `wide` is for the window, which has room for the numbers.
struct VolumeList: View {
    var wide = false
    @ObservedObject private var mixer = VolumeMixer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: wide ? 12 : 8) {
            if mixer.apps.isEmpty { Text(wide ? "No app is playing sound. When one does, you can turn it down here or send it to another speaker." : "No app is playing sound.").font(.note).foregroundStyle(.secondary) }
            Paged(items: mixer.apps, size: 4, spacing: wide ? 10 : 6) { row($0) }
            if mixer.refused { refusedNote }
            let failed = mixer.apps.filter { mixer.failed.contains($0.id) }.map(\.name)
            if !failed.isEmpty {
                Label("macOS didn't change \(failed.formatted(.list(type: .and))). Try again.", systemImage: "exclamationmark.circle")
                    .font(.note).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await mixer.watch() }
    }

    private func row(_ app: SoundApp) -> some View {
        let volume = mixer.volume(app)
        return HStack(spacing: Gap.small) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 20, height: 20).help(app.name)
                .accessibilityHidden(true)
            Text(app.name).lineLimit(1).frame(width: wide ? 130 : 100, alignment: .leading).help(app.name)
            Button { change(app) { $0.muted.toggle() } } label: {
                Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(volume.muted ? .orange : .primary).frame(width: 18)
            }
            .controlSize(.small)
            .help(volume.muted ? "Turn \(app.name)'s sound back on" : "Mute \(app.name)")
            .accessibilityLabel(volume.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
            Slider(value: Binding(get: { volume.level }, set: { level in change(app) { ($0.level, $0.muted) = (level, false) } }))
                .controlSize(.small).opacity(volume.muted ? 0.4 : 1)
                .help("\(app.name): \(volume.muted ? "muted" : "\(Int((volume.level * 100).rounded()))%")")
                .accessibilityLabel("Volume of \(app.name)")
            if wide {
                Text(volume.muted ? "Muted" : "\(Int((volume.level * 100).rounded()))%")
                    .font(.note).foregroundStyle(.secondary).monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            outputMenu(app, volume.output)
        }
    }

    private func change(_ app: SoundApp, _ edit: (inout AppVolume) -> Void) {
        var volume = mixer.volume(app)
        edit(&volume)
        mixer.set(volume, for: app)
    }

    private func outputMenu(_ app: SoundApp, _ chosen: SoundOutput?) -> some View {
        let missing = chosen.map { output in !mixer.outputs.contains { $0.id == output.id } } ?? false
        return Menu {
            Picker("Where \(app.name) plays", selection: Binding(get: { chosen?.id }, set: { id in
                change(app) { volume in volume.output = id.flatMap { id in mixer.outputs.first { $0.id == id } ?? chosen } }
            })) {
                Text("Automatic").tag(String?.none)
                ForEach(mixer.outputs) { Text($0.name).tag(Optional($0.id)) }
                if let chosen, missing { Text("\(chosen.name) (not connected)").tag(Optional(chosen.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            // Filled for a chosen one: a menu's label takes no colour.
            let symbol = missing ? "exclamationmark.triangle.fill" : chosen == nil ? "hifispeaker" : "hifispeaker.fill"
            if wide {
                MenuLabel(text: chosen?.name ?? "Automatic", symbol: symbol).frame(width: 156)
            } else { Image(systemName: symbol) }
        }
        .menuStyle(.button).menuIndicator(.hidden).controlSize(.small)
        .frame(width: wide ? 176 : 32, alignment: .leading)
        .help(missing ? "\(chosen!.name) isn't connected. \(app.name) plays on the usual output until it's back."
              : "\(app.name) plays on \(chosen?.name ?? "the usual output"). Choose another speaker.")
        .accessibilityLabel("Output for \(app.name): \(chosen?.name ?? "Automatic")")
    }

    private var refusedNote: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("To change an app's volume or output, allow MacDoc under System Audio Recording. The sound is never saved.")
                    .font(.note).fixedSize(horizontal: false, vertical: true)
                Button("Open Settings") { SoundAccess.openSettings() }.controlSize(.small)
            }
        }
    }
}
