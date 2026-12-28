import AppKit
import ServiceManagement
import SwiftUI

/// The gear beside the tabs. Opens Settings in a small popup (also with Command-comma).
struct SettingsButton: View {
    @ObservedObject var model: Model
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(open ? .primary : .secondary)
                .frame(width: 34, height: 34)
                .background(.white.opacity(open ? 0.14 : 0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(",", modifiers: .command)
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SettingsView(model: model).themed()
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @ObservedObject private var updates = Updates.shared
    @AppStorage("autoClean") private var autoClean = true
    @AppStorage("theme") private var theme = Palette.standard.id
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
                Toggle("Open MacDoc when I log in", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
                Toggle("Clean automatically when free space is under \(Int(autoCleanBelow / gb)) GB", isOn: $autoClean)
            }

            section("Updates", symbol: "arrow.triangle.2.circlepath") {
                Toggle("Check for updates once a day", isOn: $updates.automatic)
                HStack {
                    Text(lastChecked).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check now") { updates.checkNow() }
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
        .background(Backdrop())
        .preferredColorScheme(.dark)
        .onAppear { openAtLogin = SMAppService.mainApp.status == .enabled }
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
