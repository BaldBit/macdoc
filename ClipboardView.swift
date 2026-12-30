// The clipboard popup: opens on ⌘⇧V under the field being typed in, and pastes the chosen item there.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Where the popup goes: under `anchor`, above it when there's no room below, and always fully on screen.
func popupOrigin(size: CGSize, anchor: CGRect, screen: CGRect, gap: CGFloat = 6) -> CGPoint {
    var y = anchor.minY - gap - size.height
    if y < screen.minY { y = anchor.maxY + gap }
    if y + size.height > screen.maxY { y = screen.maxY - size.height }
    return CGPoint(x: max(screen.minX, min(anchor.minX, screen.maxX - size.width)), y: max(screen.minY, y))
}

/// A window that takes the keyboard without making MacDoc the active app, so the field being
/// typed in is still there to paste into.
private final class PopupPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }

    // Command combinations arrive here first, everything else through sendEvent.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class ClipboardPopup: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = ClipboardPopup()
    static let size = CGSize(width: 360, height: 440)

    @Published var query = "" { didSet { if query != oldValue { selection = rows.first?.id } } }
    @Published var selection: UUID? { didSet { if viewer.isOpen, selection != oldValue { viewSelected() } } }
    /// Items say what they are but not what's in them, while the screen is shared.
    @Published private(set) var masked = false
    @Published private(set) var canPaste = true
    @Published private(set) var message: String?
    /// Changes each time the popup opens, to start again at the top with the cursor in the search field.
    @Published private(set) var opening = 0

    let clipboard: Clipboard
    let viewer = ImageViewer()
    private var panel: PopupPanel?
    var isOpen: Bool { panel?.isVisible ?? false }

    private override init() {
        clipboard = .shared
        super.init()
    }

    /// Follows the setting: takes or gives back ⌘⇧V, and has the window ready before it's first needed.
    func update() {
        clipboard.update()
        clipboard.onTick = { [weak self] in self?.checkSharing() }
        if clipboard.isOn {
            ClipboardShortcut.shared.take()
            CursorReports.shared.start()
            _ = preparedPanel()
        } else {
            ClipboardShortcut.shared.release()
            CursorReports.shared.stop()
            close()
        }
    }

    var rows: [Clip] { clipboard.clips.filter { $0.matches(query) } }

    private func preparedPanel() -> PopupPanel {
        if let panel { return panel }
        let panel = PopupPanel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.title = "Clipboard"
        panel.delegate = self
        panel.onKey = { [weak self] in self?.handle($0) ?? false }
        let view = NSHostingView(rootView: ClipboardList(popup: self, clipboard: clipboard).themed())
        view.sizingOptions = []
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        self.panel = panel
        return panel
    }

    // MARK: Opening and closing

    func toggle() { isOpen ? close() : open() }

    func open() {
        let sharing = ScreenSharing.isOn
        if sharing, ScreenSharing.choice == .hide { NSSound.beep(); return }
        clipboard.capture()   // a copy made a moment ago
        CursorReports.shared.ask(NSWorkspace.shared.frontmostApplication)   // in case it stopped, or Accessibility was only just allowed
        let mouse = NSEvent.mouseLocation
        let anchor = focusedField() ?? CGRect(x: mouse.x, y: mouse.y - 12, width: 1, height: 12)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.minX, y: anchor.midY)) }
            ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        masked = sharing && ScreenSharing.choice == .mask
        canPaste = AXIsProcessTrusted()
        message = nil
        query = ""
        selection = clipboard.clips.first?.id
        opening += 1
        let panel = preparedPanel()
        panel.sharingType = ScreenSharing.choice == .show ? .readOnly : .none
        panel.setFrameOrigin(popupOrigin(size: Self.size, anchor: anchor, screen: screen?.visibleFrame ?? anchor))
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func close() {
        viewer.close()
        panel?.orderOut(nil)
    }

    /// Clicking anywhere else, or switching apps, closes it.
    func windowDidResignKey(_ notification: Notification) { close() }

    /// Sharing can start while the popup is open.
    private func checkSharing() {
        guard isOpen else { return }
        let sharing = ScreenSharing.isOn
        if sharing, ScreenSharing.choice == .hide { close(); return }
        let mask = sharing && ScreenSharing.choice == .mask
        if mask != masked { masked = mask }
        if mask { viewer.close() }
    }

    // MARK: Keys

    private func handle(_ event: NSEvent) -> Bool {
        // While an input method is composing (Japanese, Chinese…), arrows and Return are its own.
        if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let command = event.modifierFlags.contains(.command)
        if viewer.isOpen {
            switch event.charactersIgnoringModifiers {
            case "+", "=": viewer.zoomIn(); return true
            case "-": viewer.zoomOut(); return true
            case "0": viewer.showWhole(); return true
            case " ", "\u{1B}": viewer.close(); return true
            default: break
            }
        }
        switch event.keyCode {
        // Space looks closer, as in Finder. In a search it's a space.
        case 49 where query.isEmpty && canView: viewSelected()
        case 125: move(1)
        case 126: move(-1)
        case 36, 76: if let clip = selected { choose(clip, plain: event.modifierFlags.contains(.shift)) }
        case 53: close()
        case 51 where command: if let clip = selected { delete(clip) }
        default:
            if command, !event.modifierFlags.contains(.shift), let place = Self.numberKeys.firstIndex(of: event.keyCode) {
                let rows = self.rows
                if place < rows.count { choose(rows[place]) }
                return true
            }
            guard command, event.charactersIgnoringModifiers?.lowercased() == "p" else { return false }
            if let clip = selected { pin(clip) }
        }
        return true
    }

    /// The keys 1 to 9 above the letters. By place, as some keyboards need Shift to type the digits.
    static let numberKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    private var selected: Clip? { rows.first { $0.id == selection } }
    var canView: Bool { !masked && selected.flatMap(clipboard.store.picture) != nil }

    /// Shows the selected image bigger; closes the viewer when something else is selected.
    private func viewSelected() {
        guard !masked, let clip = selected, let picture = clipboard.store.picture(clip), let panel else { viewer.close(); return }
        viewer.show(clip, at: picture, beside: panel)
    }

    func view(_ clip: Clip) {
        selection = clip.id
        viewSelected()
    }

    private func move(_ step: Int) {
        let rows = self.rows
        guard !rows.isEmpty else { return }
        let now = rows.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : rows.count)
        selection = rows[min(max(now + step, 0), rows.count - 1)].id
    }

    // MARK: Actions

    /// Puts the item on the clipboard, gets out of the way and pastes it where the cursor was.
    func choose(_ clip: Clip, plain: Bool = false) {
        guard clipboard.copy(clip, plain: plain) else {
            message = clip.kind == .files ? "These files have been moved or deleted." : "This item's contents are gone."
            return
        }
        close()
        // Without Accessibility macOS drops the key press; the item is on the clipboard for ⌘V.
        guard AXIsProcessTrusted() else { return }
        // The other app's window needs a moment to get the keyboard back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { pressPaste() }
    }

    func pin(_ clip: Clip) { withAnimation(.snappy(duration: 0.2)) { clipboard.togglePin(clip.id) } }

    func delete(_ clip: Clip) {
        let rows = self.rows
        if clip.id == selection, let i = rows.firstIndex(where: { $0.id == clip.id }) {
            selection = i + 1 < rows.count ? rows[i + 1].id : i > 0 ? rows[i - 1].id : nil
        }
        withAnimation(.snappy(duration: 0.2)) { clipboard.delete(clip.id) }
    }

    func clear() {
        withAnimation(.snappy(duration: 0.2)) { clipboard.clear() }
        selection = rows.first?.id
    }

    func allowPasting() {
        close()
        askForAccessibility()
    }
}

/// Shows macOS's question, which adds MacDoc to the Accessibility list and leads to its switch.
func askForAccessibility() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
}

func openPasteboardSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard") {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Views

private struct ClipboardList: View {
    @ObservedObject var popup: ClipboardPopup
    @ObservedObject var clipboard: Clipboard
    @FocusState private var searching: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let rows = popup.rows
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search the clipboard", text: $popup.query).textFieldStyle(.plain).focused($searching)
                if clipboard.clips.contains(where: { !$0.pinned }) {
                    Button("Clear all") { popup.clear() }
                        .buttonStyle(.plain).font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.1), in: Capsule())
                        .help("Delete everything except pinned items")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)

            if rows.isEmpty { empty } else { list(rows) }

            footer
        }
        .frame(width: ClipboardPopup.size.width, height: ClipboardPopup.size.height)
        .background(Backdrop())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.15)))
        .preferredColorScheme(.dark)
        .onChange(of: popup.opening) { searching = true }
    }

    private func list(_ rows: [Clip]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 6) {
                    let pinned = rows.filter(\.pinned), others = rows.filter { !$0.pinned }
                    let numbers = Dictionary(uniqueKeysWithValues: rows.prefix(9).enumerated().map { ($1.id, $0 + 1) })
                    ForEach(pinned) { row($0, numbers[$0.id]) }
                    if !pinned.isEmpty, !others.isEmpty {
                        Rectangle().fill(.white.opacity(0.22)).frame(height: 1).padding(.vertical, 4)
                    }
                    ForEach(others) { row($0, numbers[$0.id]) }
                }
                .padding(.horizontal, 10).padding(.vertical, 2)
            }
            .themedScroll()
            .rowsStayInside()
            .onChange(of: popup.selection) { _, id in if let id { scroll.scrollTo(id) } }
            .onChange(of: popup.opening) { if let id = rows.first?.id { scroll.scrollTo(id, anchor: .top) } }
        }
    }

    private func row(_ clip: Clip, _ number: Int?) -> some View {
        ClipRow(clip: clip, picture: clipboard.store.picture(clip), number: number, selected: clip.id == popup.selection, masked: popup.masked, popup: popup)
            .transition(.listRow)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard").font(.system(size: 30)).foregroundStyle(palette.accent)
            Text(popup.query.isEmpty ? "Nothing copied yet" : "No matches").font(.headline)
            if popup.query.isEmpty {
                Text("Text, images and files you copy show up here.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var footer: some View {
        Group {
            if let message = popup.message {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if !clipboard.canRead {
                HStack {
                    Text("macOS isn't letting MacDoc see what you copy.").foregroundStyle(.orange)
                    Spacer()
                    Button("Allow…") { popup.close(); openPasteboardSettings() }.buttonStyle(.link)
                }
            } else if !popup.canPaste {
                HStack {
                    Text("Choose an item, then press ⌘V.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Paste for me…") { popup.allowPasting() }.buttonStyle(.link)
                }
            } else {
                HStack(spacing: 12) {
                    Text("↩ Paste")
                    if popup.canView { Text("Space View") } else { Text("⇧↩ Plain text") }
                    Text("⌘P Pin")
                    Text("⌘⌫ Delete")
                }
                .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.white.opacity(0.04))
    }
}

private struct ClipRow: View {
    let clip: Clip
    let picture: URL?
    /// Command and this number pastes it.
    let number: Int?
    let selected: Bool
    let masked: Bool
    let popup: ClipboardPopup
    @State private var hovering = false
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                if masked {
                    Label("••••••••••••", systemImage: symbol).foregroundStyle(.secondary)
                } else {
                    contents
                }
                HStack(spacing: 6) {
                    if let number {
                        Text("⌘\(number)").font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    Text(caption).font(.caption2).lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 4) {
                button(clip.pinned ? "pin.fill" : "pin", clip.pinned ? "Unpin" : "Pin to the top", shown: clip.pinned || hovering || selected,
                       tint: clip.pinned ? palette.accent : .secondary) { popup.pin(clip) }
                if picture != nil, !masked {
                    button("arrow.up.left.and.arrow.down.right", "View bigger", shown: hovering || selected, tint: .secondary) { popup.view(clip) }
                }
                button("trash", "Delete", shown: hovering || selected, tint: .secondary) { popup.delete(clip) }
            }
        }
        .padding(10)
        .background(.white.opacity(selected ? 0.14 : hovering ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(selected ? palette.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { popup.choose(clip) }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { popup.choose(clip) }
    }

    @ViewBuilder private var contents: some View {
        switch clip.kind {
        case .text:
            Text(clip.preview.prefix(300)).font(.callout).lineLimit(3)
        case .image:
            if let picture { ClipThumbnail(clip: clip, url: picture) }
        case .files:
            if let picture { ClipThumbnail(clip: clip, url: picture) }
            ForEach(clip.files.prefix(3), id: \.self) { path in
                HStack(spacing: 6) {
                    Image(nsImage: icon(path)).resizable().frame(width: 18, height: 18)
                    Text((path as NSString).lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                }
            }
            if clip.files.count > 3 { Text("and \(clip.files.count - 3) more").font(.caption).foregroundStyle(.secondary) }
        }
    }

    /// By kind, not read from the file: a file on a server that's gone would hold the list up.
    private func icon(_ path: String) -> NSImage {
        let type = path.hasSuffix("/") && !path.hasSuffix(".app/") ? UTType.folder : UTType(filenameExtension: (path as NSString).pathExtension)
        return NSWorkspace.shared.icon(for: type ?? .data)
    }

    private var symbol: String {
        switch clip.kind { case .text: "text.alignleft"; case .image: "photo"; case .files: "doc" }
    }

    private var caption: String {
        let kind = switch clip.kind {
        case .text: "Text"
        case .image: "Image, \(clip.width) × \(clip.height)"
        case .files: clip.width > 0 ? "Image file, \(clip.width) × \(clip.height)" : clip.files.count == 1 ? "File" : "\(clip.files.count) files"
        }
        let age = Date().timeIntervalSince(clip.date)
        let time = age < 60 ? "just now" : Self.ago.localizedString(for: clip.date, relativeTo: Date())
        return [kind, clip.app, time].compactMap { $0 }.joined(separator: " · ")
    }
    private static let ago = RelativeDateTimeFormatter()

    /// Always there for VoiceOver, seen when pointed at or selected.
    private func button(_ symbol: String, _ help: String, shown: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(shown ? 1 : 0)
        .help(help).accessibilityLabel(help)
    }
}

/// A small copy of an image, made off the main thread and kept while memory allows.
private struct ClipThumbnail: View {
    let clip: Clip
    let url: URL
    @State private var image: NSImage?
    // By item, not by file: a file that changed and was copied again shows as it is now.
    private static let cache = NSCache<NSUUID, NSImage>()

    var body: some View {
        let shown = image ?? Self.cache.object(forKey: clip.id as NSUUID)
        // The room it needs is known beforehand, so rows don't jump when it arrives.
        let width = CGFloat(clip.width), height = CGFloat(clip.height)
        let scale = min(1, 270 / max(width, 1), 90 / max(height, 1))
        Group {
            if let shown { Image(nsImage: shown).resizable().interpolation(.high) } else { Color.white.opacity(0.06) }
        }
        .frame(width: max(width * scale, 12), height: max(height * scale, 12))
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .task(id: clip.id) {
            guard shown == nil else { return }
            let url = self.url
            let small = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = openPicture(url) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 540] as CFDictionary)
            }.value
            guard let small else { return }
            let made = NSImage(cgImage: small, size: .zero)
            Self.cache.setObject(made, forKey: clip.id as NSUUID)
            image = made
        }
    }
}

// MARK: - Settings

/// What the Clipboard section of Settings shows: who uses ⌘⇧V now, and one click to take it over.
struct ClipboardSettings: View {
    @ObservedObject private var clipboard = Clipboard.shared
    @ObservedObject private var shortcut = ClipboardShortcut.shared
    @AppStorage(Clipboard.setting) private var on = false
    @AppStorage(Clipboard.keepSetting) private var keep = Clipboard.keepDefault
    @AppStorage(ScreenSharing.setting) private var sharing = ScreenSharing.Choice.mask
    @State private var uses: [ShortcutUse]?
    @State private var canPaste = AXIsProcessTrusted()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingSwitch("Clipboard history", "Press ⌘⇧V in any app to see what you copied before.", isOn: Binding(get: { on }, set: set))
            whoUsesIt
            if on {
                if !shortcut.held {
                    row("Another app has locked ⌘⇧V. Quit that app, then try again.", button: "Try again") { shortcut.take() }
                }
                if !clipboard.canRead {
                    row("Set MacDoc to Allow in Paste from Other Apps, so it can see what you copy.", button: "Open") { openPasteboardSettings() }
                }
                Divider()
                choice("Keep items for") {
                    Picker("Keep items for", selection: $keep) {
                        ForEach(ClipRules.durations, id: \.seconds) { Text($0.name).tag($0.seconds) }
                    }
                }
                .onChange(of: keep) { clipboard.prune() }
                if ScreenSharing.known {
                    choice("When sharing the screen") {
                        Picker("When sharing the screen", selection: $sharing) {
                            ForEach(ScreenSharing.Choice.allCases, id: \.self) { Text($0.name).tag($0) }
                        }
                    }
                } else {
                    note("This version of macOS doesn't tell MacDoc when the screen is shared, so items can't be hidden then.")
                }
                note("Pinned items stay until you delete them. Passwords that password managers mark as private are never kept.")
            }
            if !canPaste {
                row(on ? "Allow Accessibility, so MacDoc can paste for you and open next to the field you're typing in."
                       : "Allow Accessibility to see which apps use ⌘⇧V.", button: "Allow…") { askForAccessibility() }
            }
            if !clipboard.clips.isEmpty {
                Button("Delete clipboard history…") { confirmDelete() }.controlSize(.small)
                    .help("Deletes every item, pinned ones too. This can't be undone.")
            }
        }
        .task(id: canPaste) {
            let system = systemUsesShortcut()
            let found = await Task.detached(priority: .userInitiated) { findShortcutUses(system: system) }.value
            uses = found
        }
        .task {
            // The switches are in System Settings; notice them being turned on.
            while !Task.isCancelled {
                canPaste = AXIsProcessTrusted()
                clipboard.refreshAccess()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A menu lined up on the right, under the switches.
    private func choice<Menu: View>(_ title: String, @ViewBuilder menu: () -> Menu) -> some View {
        HStack {
            Text(title).accessibilityHidden(true)   // the menu says it too
            Spacer(minLength: 8)
            menu().labelsHidden().fixedSize()
        }
    }

    @ViewBuilder private var whoUsesIt: some View {
        if let uses, !uses.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(on && shortcut.held ? "MacDoc has ⌘⇧V. It replaces:" : "⌘⇧V is used by:").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if !on { Button("Use it for MacDoc") { set(true) } }
                }
                ForEach(uses) { use in
                    HStack(spacing: 8) {
                        Image(nsImage: use.path.map { NSWorkspace.shared.icon(forFile: $0) }
                            ?? NSImage(systemSymbolName: "apple.logo", accessibilityDescription: nil) ?? NSImage())
                            .resizable().scaledToFit().frame(width: 18, height: 18)
                        Text(use.app).fontWeight(.medium)
                        Text(use.action).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .font(.subheadline)
                }
                if on && shortcut.held { note("To paste without formatting, press ⇧↩ in the clipboard. Turn this off to give ⌘⇧V back.") }
            }
        } else if uses != nil, canPaste, !on {
            note("No open app has ⌘⇧V in its menus.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(text).font(.subheadline).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(button, action: action)
        }
    }

    private func set(_ value: Bool) {
        on = value
        ClipboardPopup.shared.update()
        if value, !AXIsProcessTrusted() { askForAccessibility() }
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = "Delete the clipboard history?"
        alert.informativeText = "Every item goes for good, pinned ones too."
        alert.addButton(withTitle: "Delete History")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { clipboard.deleteEverything() }
    }
}
