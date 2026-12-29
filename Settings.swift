import AppKit
import ServiceManagement
import SwiftUI

/// The gear beside the tabs. Opens the Settings card (also with Command-comma).
/// A red dot on it means a new version is waiting.
struct SettingsButton: View {
    @Binding var open: Bool
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(open ? .primary : .secondary)
                .frame(width: 34, height: 34)
                .background(.white.opacity(open ? 0.14 : 0.06), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if updates.available != nil {
                        Circle().fill(.red)
                            .frame(width: 10, height: 10)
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

/// Settings as a card in the window, with a pointer up to the gear. Card and pointer are
/// one shape filled by one backdrop, so their colours always match.
struct SettingsPopup: View {
    @ObservedObject var model: Model
    var close: () -> Void
    /// From the card's right edge to the middle of the gear above it (gear: 24 pt from the
    /// window's edge plus half its 34 pt width; card: 8 pt from the edge). Leaves the
    /// pointer well clear of the rounded corner.
    static let pointerInset: CGFloat = 24 + 17 - 8

    var body: some View {
        let shape = Callout(pointerInset: Self.pointerInset)
        ViewThatFits(in: .vertical) {
            SettingsView(model: model)
            ScrollView { SettingsView(model: model) }.themedScroll()
        }
        .padding(.top, Callout.pointerHeight)
        .frame(width: 380)
        .background(Backdrop().clipShape(shape))
        .overlay(shape.stroke(.white.opacity(0.12), lineWidth: 1))
        .compositingGroup()
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .background {
            // Escape closes the card.
            Button("", action: close).keyboardShortcut(.cancelAction).opacity(0)
        }
    }
}

/// A rounded card with a small pointer on its top edge, drawn as one outline so the
/// border runs up into the pointer instead of across its base.
struct Callout: Shape {
    static let pointerHeight: CGFloat = 9
    var pointerInset: CGFloat
    var radius: CGFloat = 14
    private let halfWidth: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let top = rect.minY + Self.pointerHeight
        let r = radius
        let tipX = rect.maxX - pointerInset
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: top))
        // Along the top to the pointer, up to its rounded tip and back down.
        p.addLine(to: CGPoint(x: tipX - halfWidth, y: top))
        p.addCurve(to: CGPoint(x: tipX, y: rect.minY),
                   control1: CGPoint(x: tipX - halfWidth * 0.45, y: top),
                   control2: CGPoint(x: tipX - halfWidth * 0.3, y: rect.minY))
        p.addCurve(to: CGPoint(x: tipX + halfWidth, y: top),
                   control1: CGPoint(x: tipX + halfWidth * 0.3, y: rect.minY),
                   control2: CGPoint(x: tipX + halfWidth * 0.45, y: top))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: top))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: top), tangent2End: CGPoint(x: rect.maxX, y: top + r), radius: r)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY), radius: r)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - r), radius: r)
        p.addLine(to: CGPoint(x: rect.minX, y: top + r))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: top), tangent2End: CGPoint(x: rect.minX + r, y: top), radius: r)
        p.closeSubpath()
        return p
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @ObservedObject private var updates = Updates.shared
    @AppStorage("autoClean") private var autoClean = true
    @AppStorage(Recorder.setting) private var history = true
    @AppStorage("theme") private var theme = Palette.standard.id
    @AppStorage("menuBar") private var menuBar = true
    @AppStorage("menuBarCPU") private var showCPU = false
    @AppStorage("menuBarMemory") private var showMemory = true
    @AppStorage("menuBarDisk") private var showDisk = true
    @AppStorage("menuBarVPN") private var showVPN = true
    @AppStorage("menuBarValues") private var showValues = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MacDoc").font(.system(.title3, design: .rounded).bold())
                    Text("Version \(appVersion)").font(.caption).foregroundStyle(.secondary)
                }
            }

            section("General", symbol: "slider.horizontal.3") {
                switchRow("Open MacDoc when I log in", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
                switchRow("Clean automatically when free space is under \(Int(autoCleanBelow / gb)) GB", isOn: $autoClean)
                switchRow("Keep a 7-day history on this Mac", isOn: Binding(get: { history }, set: { history = $0; Recorder.shared.update() }))
                Button("Delete history now") { confirmDeleteHistory() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    .help("Deletes every saved reading. This can't be undone.")
            }

            section("Menu bar", symbol: "menubar.rectangle") {
                switchRow("Show MacDoc in the menu bar", isOn: $menuBar)
                if menuBar {
                    Text("Show").font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                        checkbox("Processor", symbol: "cpu", isOn: $showCPU)
                        checkbox("Memory", symbol: "memorychip", isOn: $showMemory)
                        checkbox("Disk space", symbol: "internaldrive", isOn: $showDisk)
                        checkbox("VPN", symbol: "checkmark.shield", isOn: $showVPN)
                    }
                    switchRow("Show percentages", isOn: $showValues)
                    if !showCPU && !showMemory && !showDisk && !showVPN {
                        Text("Nothing chosen: the menu bar shows MacDoc's icon.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("To open MacDoc again, open it from your Applications folder.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            section("Clipboard", symbol: "doc.on.clipboard") { ClipboardSettings() }

            section("Updates", symbol: "arrow.triangle.2.circlepath") {
                switchRow("Check for updates once a day", isOn: $updates.automatic)
                HStack {
                    if let version = updates.available {
                        Label("MacDoc \(version) is ready", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(.red)
                    } else {
                        Text(lastChecked).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(updates.available == nil ? "Check now" : "Update") { updates.checkNow() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!updates.canCheck)
                }
            }

            section("Theme", symbol: "paintpalette.fill") {
                HStack(spacing: 10) {
                    ForEach(Palette.all) { swatch($0) }
                }
            }

            section("About", symbol: "info.circle.fill") {
                HStack(spacing: 4) {
                    Text("Made by")
                    Link("BaldBit", destination: URL(string: "https://github.com/BaldBit")!).fontWeight(.semibold)
                }
                .font(.callout)
                HStack(spacing: 8) {
                    linkPill("GitHub profile", symbol: "person.crop.circle", url: "https://github.com/BaldBit")
                    linkPill("Portfolio", symbol: "globe", url: "https://www.roshanind.dev/")
                    linkPill("Source", symbol: "chevron.left.forwardslash.chevron.right", url: "https://github.com/BaldBit/macdoc")
                }
                Button("MacDoc and Sparkle (updates) are MIT licensed") { openLicences() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    .help("Show the licence files")
            }
        }
        .toggleStyle(.switch)
        .tint(palette.accent)
        .padding(20)
        .frame(width: 380)
        .onAppear { openAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func checkbox(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Label(title, systemImage: symbol) }
            .toggleStyle(.checkbox)
    }

    /// A setting on the left, its switch lined up on the right.
    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden()
        }
    }

    private func section<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func swatch(_ p: Palette) -> some View {
        let chosen = theme == p.id
        return Button { withAnimation(.snappy) { theme = p.id } } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: p.background, startPoint: .topLeading, endPoint: .bottomTrailing))
                    Capsule().fill(p.gradient).frame(width: 34, height: 9).padding(8)
                }
                .frame(width: 58, height: 42)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(chosen ? .white : .white.opacity(0.15), lineWidth: chosen ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, p.accent)
                            .font(.system(size: 14)).padding(4)
                    }
                }
                Text(p.name).font(.caption2).foregroundStyle(chosen ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(p.name) theme")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func linkPill(_ title: String, symbol: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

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
