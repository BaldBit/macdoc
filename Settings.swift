import AppKit
import ServiceManagement
import SwiftUI

/// The gear in the title bar. Opens and closes Settings (also with Command-comma).
/// A red dot on it means a new version is waiting.
struct SettingsButton: View {
    static let size: CGFloat = 24
    /// From the window's right edge: as far as the window buttons are from the left one.
    static let trailing: CGFloat = 8
    @Binding var open: Bool
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "gearshape.fill")
                .font(.symbol)
                .foregroundStyle(open ? .primary : .secondary)
                .frame(width: Self.size, height: Self.size)
                .background(.white.opacity(open ? 0.14 : 0.06), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if updates.available != nil {
                        Circle().fill(.red)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1.5))
                            .shadow(color: .red.opacity(0.7), radius: 4)
                            .offset(x: 1, y: -1)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(",", modifiers: .command)
        .help(updates.available.map { "MacDoc \($0) is ready to install. Open Settings to update." } ?? "Settings (⌘,)")
        .accessibilityLabel(updates.available == nil ? "Settings" : "Settings, update available")
        .animation(.spring(duration: 0.4), value: updates.available)
    }
}

/// The heart in the title bar, before the gear. Opens MacDoc's GitHub Sponsors page.
struct SponsorButton: View {
    static let page = "https://github.com/sponsors/BaldBit"
    static let pink = Color(red: 0.96, green: 0.42, blue: 0.68)

    var body: some View {
        Button { NSWorkspace.shared.open(URL(string: Self.page)!) } label: {
            Image(systemName: "heart.fill")
                .font(.symbol)
                .foregroundStyle(Self.pink)
                .frame(width: SettingsButton.size, height: SettingsButton.size)
                .background(.white.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Sponsor MacDoc on GitHub")
        .accessibilityLabel("Sponsor MacDoc on GitHub")
    }
}

/// Settings, over the whole window. Every group is on one page, so nothing has to be looked for.
struct SettingsPage: View {
    @ObservedObject var model: Model
    var close: () -> Void
    @ObservedObject private var updates = Updates.shared
    @AppStorage("autoClean") private var autoClean = true
    @AppStorage(Recorder.setting) private var history = true
    @AppStorage("theme") private var theme = Palette.standard.id
    @AppStorage(CameraMethod.setting) private var cameraMethod = CameraMethod.quick
    @AppStorage("menuBar") private var menuBar = true
    @AppStorage("menuBarCPU") private var showCPU = false
    @AppStorage("menuBarMemory") private var showMemory = true
    @AppStorage("menuBarDisk") private var showDisk = true
    @AppStorage("menuBarVPN") private var showVPN = true
    @AppStorage("menuBarValues") private var showValues = true
    @AppStorage("menuBarUtilities") private var utilities = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(.pageTitle)
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Gap.page).padding(.top, Gap.cards)

            Page {
                HStack(alignment: .top, spacing: Gap.cards) {
                    VStack(spacing: Gap.cards) { general; updating }
                    VStack(spacing: Gap.cards) { menuBarItem; appearance }
                    VStack(spacing: Gap.cards) { clipboard; camera }
                }
                about
            }
        }
        .onAppear { openAtLogin = SMAppService.mainApp.status == .enabled }
    }

    // MARK: Groups

    private var general: some View {
        SettingsGroup("General", symbol: "slider.horizontal.3") {
            SettingSwitch("Open at login", "MacDoc starts with your Mac and keeps an eye on it.",
                          isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
            Divider()
            SettingSwitch("Clean automatically", "Clears caches and build leftovers when free space is under \(Int(autoCleanBelow / gb)) GB. Never your documents.",
                          isOn: $autoClean)
            Divider()
            SettingSwitch("Keep a 7-day history", "Shows what slowed your Mac down. It stays on this Mac.",
                          isOn: Binding(get: { history }, set: { history = $0; Recorder.shared.update() }))
            Button("Delete history…") { confirmDeleteHistory() }.controlSize(.small)
        }
    }

    private var camera: some View {
        SettingsGroup("Turning the camera off", symbol: "video.slash.fill") {
            ForEach(CameraMethod.allCases, id: \.self) { choice($0) }
        }
    }

    private var clipboard: some View {
        SettingsGroup("Clipboard", symbol: "doc.on.clipboard") { ClipboardSettings() }
    }

    private var appearance: some View {
        SettingsGroup("Theme", symbol: "paintpalette.fill") {
            HStack(spacing: 10) { ForEach(Palette.all) { swatch($0) } }
        }
    }

    private var menuBarItem: some View {
        SettingsGroup("Menu bar", symbol: "menubar.rectangle") {
            SettingSwitch("Show gauges in the menu bar",
                          !menuBar ? utilities ? "The utilities icon opens both." : "To open MacDoc again, use your Applications folder."
                              : showCPU || showMemory || showDisk ? "Choose what it shows:" : (utilities ? "With nothing chosen, the utilities icon opens both:" : "With nothing chosen, it shows MacDoc's icon:"),
                          isOn: $menuBar)
            Group {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    tile("Processor", symbol: "cpu", isOn: $showCPU)
                    tile("Memory", symbol: "memorychip", isOn: $showMemory)
                    tile("Disk space", symbol: "internaldrive", isOn: $showDisk)
                }
                Divider()
                SettingSwitch("Show percentages", "The number beside each ring.", isOn: $showValues)
            }
            .disabled(!menuBar).opacity(menuBar ? 1 : 0.45)
            Divider()
            SettingSwitch("Show utilities in the menu bar", "MacDoc's icon, for volume, VPN, batteries, camera and keep awake.", isOn: $utilities)
            SettingSwitch("Show a shield while a VPN is on", "Green, beside the utilities icon.", isOn: $showVPN)
                .disabled(!utilities).opacity(utilities ? 1 : 0.45)
        }
    }

    private var updating: some View {
        SettingsGroup("Updates", symbol: "arrow.triangle.2.circlepath") {
            SettingSwitch("Check for updates once a day", "Asks before it installs anything.", isOn: $updates.automatic)
            Divider()
            HStack {
                if let version = updates.available {
                    Label("MacDoc \(version) is ready", systemImage: "arrow.down.circle.fill")
                        .fontWeight(.semibold).foregroundStyle(.red)
                } else {
                    Text(lastChecked).font(.note).foregroundStyle(.secondary)
                }
                Spacer()
                Button(updates.available == nil ? "Check now" : "Update…") { updates.checkNow() }.disabled(!updates.canCheck)
            }
        }
    }

    private var about: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("MacDoc \(appVersion)").font(.strong)
                Text("© 2026 BaldBit. MIT licensed, as is Sparkle, which installs updates.").font(.note).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: Gap.small) {
                HStack(spacing: Gap.small) {
                    Button { open(SponsorButton.page) } label: {
                        Label { Text("Sponsor") } icon: { Image(systemName: "heart.fill").foregroundStyle(SponsorButton.pink) }
                    }
                    .help("Sponsor MacDoc on GitHub")
                    Button("Source code") { open("https://github.com/BaldBit/macdoc") }
                    Button("GitHub profile") { open("https://github.com/BaldBit") }
                    Button("Portfolio") { open("https://www.roshanind.dev/") }
                }
                HStack(spacing: Gap.small) {
                    Button("Privacy Policy") { open("https://baldbit.github.io/macdoc/privacy.html") }
                    Button("Terms of Use") { open("https://baldbit.github.io/macdoc/terms.html") }
                    Button("Licences") { openLicences() }
                }
            }
            .fixedSize()
        }
        .panel()
    }

    // MARK: Pieces

    /// One thing the menu bar can show. The tick says it's on, not only the colour.
    private func tile(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.symbolMedium).frame(height: 20)
                Text(title).font(.note).lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundStyle(isOn.wrappedValue ? .primary : .secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .overlay(alignment: .topTrailing) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(isOn.wrappedValue ? .white : .secondary, palette.accent)
                    .font(.symbol).padding(6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle(chosen: isOn.wrappedValue, tint: palette.accent))
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func choice(_ method: CameraMethod) -> some View {
        let chosen = cameraMethod == method
        return Button { cameraMethod = method } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette).foregroundStyle(chosen ? .white : .secondary, palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(method.title)
                    Text(method.detail).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10).contentShape(Rectangle())
        }
        .buttonStyle(TileStyle(chosen: chosen, tint: palette.accent))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func swatch(_ p: Palette) -> some View {
        let chosen = theme == p.id
        return Button { withAnimation(.snappy) { theme = p.id } } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: Corner.row, style: .continuous)
                        .fill(LinearGradient(colors: p.background, startPoint: .topLeading, endPoint: .bottomTrailing))
                    Capsule().fill(p.gradient).frame(width: 34, height: 9).padding(8)
                }
                .frame(maxWidth: .infinity).frame(height: 52)
                .overlay(RoundedRectangle(cornerRadius: Corner.row, style: .continuous)
                    .strokeBorder(chosen ? .white : .white.opacity(0.15), lineWidth: chosen ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, p.accent)
                            .font(.symbol).padding(5)
                    }
                }
                Text(p.name).font(.note).foregroundStyle(chosen ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(p.name) theme")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }

    private var lastChecked: String {
        guard let date = updates.lastChecked else { return "Not checked yet" }
        return "Last checked " + RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }

    private func confirmDeleteHistory() {
        let alert = NSAlert()
        alert.messageText = "Delete MacDoc's history?"
        alert.informativeText = "Every saved reading goes for good, and the History tab starts again from now."
        alert.addButton(withTitle: "Delete History")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { Recorder.shared.deleteAll() }
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { model.log("Open at login failed: \(error.localizedDescription)") }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func openLicences() {
        for name in ["LICENSE", "Sparkle-LICENSE"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "txt") { NSWorkspace.shared.open(url) }
        }
    }
}

/// A titled card of settings.
struct SettingsGroup<Content: View>: View {
    let title: String, symbol: String
    let content: Content

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        (self.title, self.symbol, self.content) = (title, symbol, content())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: title, symbol: symbol)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }
}

/// A setting, what it does, and its switch lined up on the right.
struct SettingSwitch: View {
    let title: String, detail: String
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String, isOn: Binding<Bool>) {
        (self.title, self.detail, _isOn) = (title, detail, isOn)
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.macSwitch)
    }
}

private struct TileStyle: ButtonStyle {
    let chosen: Bool, tint: Color
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Corner.row, style: .continuous)
        configuration.label
            .background(chosen ? tint.opacity(0.18) : .white.opacity(hovering ? 0.10 : 0.05), in: shape)
            .overlay(shape.strokeBorder(chosen ? tint.opacity(0.7) : .white.opacity(0.14), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .onHover { hovering = $0 }
    }
}
