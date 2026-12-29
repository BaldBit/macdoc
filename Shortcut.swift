// The clipboard's ⌘⇧V: taking it over from other apps, and finding out which apps use it.

import AppKit
import Carbon.HIToolbox

/// The key that types a letter while Command is held, on the current keyboard layout. "V" isn't
/// in the same place on every one. Main thread only: macOS stops the app if it's asked elsewhere.
@MainActor
func keyCode(for letter: String) -> CGKeyCode? {
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
    return data.withUnsafeBytes { raw -> CGKeyCode? in
        guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
        for code in 0..<UInt16(128) {
            var dead: UInt32 = 0, length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                                 OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters) == noErr, length > 0 else { continue }
            if String(utf16CodeUnits: characters, count: length).lowercased() == letter { return code }
        }
        return nil
    }
}

/// ⌘⇧V everywhere on the Mac. It's registered as exclusive: macOS then gives it to MacDoc alone,
/// ahead of the app in front and of other background apps, and gives it back when MacDoc lets go or quits.
@MainActor
final class ClipboardShortcut: ObservableObject {
    static let shared = ClipboardShortcut()

    /// False while another app holds the shortcut exclusively, which macOS doesn't let anyone override.
    @Published private(set) var held = false
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var layoutObserver: NSObjectProtocol?

    func take() {
        if handler == nil {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, _, _ in
                MainActor.assumeIsolated { ClipboardPopup.shared.toggle() }
                return noErr
            }, 1, &pressed, nil, &handler)
            layoutObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if ClipboardShortcut.shared.hotKey != nil { ClipboardShortcut.shared.take() } }
            }
        }
        release()
        let id = EventHotKeyID(signature: OSType(0x4D44_4356), id: 1)   // "MDCV"
        let status = RegisterEventHotKey(UInt32(keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)), UInt32(cmdKey | shiftKey), id,
                                         GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &hotKey)
        held = status == noErr
    }

    func release() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        held = false
    }
}

/// Presses ⌘V in whichever app is in front.
@MainActor
func pressPaste() {
    let source = CGEventSource(stateID: .combinedSessionState)
    let key = keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
        event?.flags = .maskCommand   // not Shift, even if it's still held from ⌘⇧V
        event?.post(tap: .cgSessionEventTap)
    }
}

// MARK: - Who uses it

/// Something ⌘⇧V does in an app.
struct ShortcutUse: Identifiable, Equatable {
    let app: String
    let action: String
    let path: String?
    var id: String { "\(app)-\(action)" }
}

/// Background apps that open with ⌘⇧V unless told otherwise. macOS doesn't say which app
/// registered a background shortcut, so these are recognised by name.
private let clipboardApps: Set<String> = ["com.wiheads.paste", "com.generalarcade.flycut", "com.clipy-app.Clipy", "com.tapbots.Pastebot2Mac"]

/// Looks through the menus of every open app for ⌘⇧V. Reading menus needs Accessibility.
/// Takes up to a second or so; call it off the main thread, with `systemUsesShortcut()` asked on it before.
func findShortcutUses(system: Bool) -> [ShortcutUse] {
    var uses: [ShortcutUse] = []
    if system { uses.append(ShortcutUse(app: "macOS", action: "A shortcut set in Keyboard settings", path: nil)) }
    let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != getpid() }
    for app in apps where clipboardApps.contains(app.bundleIdentifier ?? "") {
        uses.append(ShortcutUse(app: app.localizedName ?? "", action: "Opens its clipboard, unless you changed it", path: app.bundleURL?.path))
    }
    guard AXIsProcessTrusted() else { return uses }
    let windowed = apps.filter { $0.activationPolicy == .regular }
    let lock = NSLock()
    var found: [ShortcutUse] = []
    DispatchQueue.concurrentPerform(iterations: windowed.count) { i in
        let app = windowed[i]
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        guard let bar = axValue(element, kAXMenuBarAttribute) else { return }
        // The first menu is Apple's, the same in every app.
        let titles = Set(axChildren(bar as! AXUIElement).dropFirst().flatMap { shortcutTitles(in: $0, depth: 0) })
        lock.withLock { found += titles.map { ShortcutUse(app: app.localizedName ?? "", action: $0, path: app.bundleURL?.path) } }
    }
    return uses + found.sorted { ($0.app, $0.action) < ($1.app, $1.action) }
}

private func shortcutTitles(in element: AXUIElement, depth: Int) -> [String] {
    var titles: [String] = []
    for child in axChildren(element).prefix(200) {
        var values: CFArray?
        let names = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXTitleAttribute] as CFArray
        // Modifiers: 1 is Shift, and Command is implied.
        if AXUIElementCopyMultipleAttributeValues(child, names, [], &values) == .success, let values = values as? [Any], values.count == 3,
           (values[0] as? String)?.uppercased() == "V", values[1] as? Int == 1 {
            titles.append(values[2] as? String ?? "A menu command")
        }
        // Menu bar item, menu, command, submenu, its command.
        if depth < 3 { titles += shortcutTitles(in: child, depth: depth + 1) }
    }
    return titles
}

/// Whether ⌘⇧V is one of macOS's own keyboard shortcuts on this Mac.
@MainActor
func systemUsesShortcut() -> Bool {
    var list: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
    let v = Int(keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V))
    return keys.contains {
        $0[kHISymbolicHotKeyEnabled as String] as? Bool == true && $0[kHISymbolicHotKeyCode as String] as? Int == v
            && $0[kHISymbolicHotKeyModifiers as String] as? Int == cmdKey | shiftKey
    }
}

// MARK: - Reading other apps

func axValue(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

private func axChildren(_ element: AXUIElement) -> [AXUIElement] { axValue(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

/// Chromium apps (VS Code, Teams, Edge, Chrome…) only say where their cursor is once something has asked
/// what they are, and need a moment to start. So each app is asked when it comes to the front, and it's
/// ready by the time ⌘⇧V is pressed. Their AXManualAccessibility switch would do it too, but VS Code takes
/// that for a screen reader: it asks about it and changes its editor.
@MainActor
final class CursorReports {
    static let shared = CursorReports()
    private var observer: NSObjectProtocol?
    private let queue = DispatchQueue(label: "cursor-reports", qos: .utility)

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { CursorReports.shared.ask(app) }
        }
        ask(NSWorkspace.shared.frontmostApplication)
    }

    func ask(_ app: NSRunningApplication?) {
        guard observer != nil, AXIsProcessTrusted(), let pid = app?.processIdentifier, pid != getpid() else { return }
        queue.async {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 1)
            _ = axValue(element, kAXRoleAttribute)
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }
}

/// Where the text field being typed in is, in AppKit's coordinates. For a tall one, such as a document,
/// the line with the cursor. Nil when there's no field, or the app doesn't answer straight away.
@MainActor
func focusedField() -> CGRect? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
          let main = NSScreen.screens.first else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.1)
    guard let value = axValue(element, kAXFocusedUIElementAttribute) else { return nil }
    let field = value as! AXUIElement
    AXUIElementSetMessagingTimeout(field, 0.1)
    guard let role = axValue(field, kAXRoleAttribute) as? String else { return nil }
    if ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
        // Editors in web pages have other roles, but their cursor can be moved.
        var editable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(field, kAXSelectedTextRangeAttribute as CFString, &editable) == .success, editable.boolValue else { return nil }
    }
    func rect(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) && rect.height > 0 ? rect : nil
    }
    // Accessibility measures from the top of the main screen, AppKit from its bottom.
    func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: main.frame.maxY - r.maxY, width: r.width, height: r.height) }

    guard let frame = rect(axValue(field, "AXFrame")) else { return nil }
    if frame.height <= 160 { return flipped(frame) }
    // Nothing typed yet: the cursor is on the first line.
    if axValue(field, kAXNumberOfCharactersAttribute) as? Int == 0 {
        return flipped(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 20))
    }
    guard let value = axValue(field, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    func bounds(_ location: Int, _ length: Int) -> CGRect? {
        var range = CFRange(location: location, length: length), found: CFTypeRef?
        guard let value = AXValueCreate(.cfRange, &range) else { return nil }
        AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString, value, &found)
        guard let line = rect(found), frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: line.minX, y: line.midY)) else { return nil }
        return line
    }
    // Measured by the characters around the cursor: with nothing selected, many apps give no answer,
    // and macOS's own text views answer one line too high.
    if let line = bounds(range.location, max(range.length, 1)) { return flipped(line) }
    guard range.location > 0, let before = bounds(range.location - 1, 1) else {
        guard let line = line(in: field), let place = rect(axValue(line, "AXFrame")), place.height <= 160 else { return nil }
        return flipped(place)
    }
    var last = CFRange(location: range.location - 1, length: 1), character: CFTypeRef?
    if let value = AXValueCreate(.cfRange, &last) {
        AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, value, &character)
    }
    // After a line break, the cursor is at the start of the next line.
    if character as? String == "\n" { return flipped(CGRect(x: frame.minX, y: before.maxY, width: 1, height: before.height)) }
    return flipped(CGRect(x: before.maxX, y: before.minY, width: 1, height: before.height))
}

/// The piece of text the cursor is in, usually a line or paragraph. Browsers answer this even when they
/// don't say where in it the cursor is.
private func line(in field: AXUIElement) -> AXUIElement? {
    guard let selection = axValue(field, "AXSelectedTextMarkerRange"), CFGetTypeID(selection) == AXTextMarkerRangeGetTypeID() else { return nil }
    var found: CFTypeRef?
    AXUIElementCopyParameterizedAttributeValue(field, "AXUIElementForTextMarker" as CFString,
                                               AXTextMarkerRangeCopyStartMarker(selection as! AXTextMarkerRange), &found)
    guard let found, CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
    return (found as! AXUIElement)
}
