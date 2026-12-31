// The MacDoc window, the menu bar panel and their animated pieces.

import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Shared pieces

struct Panel: ViewModifier {
    var highlight: Color? = nil
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder((highlight ?? .white).opacity(highlight == nil ? 0.08 : 0.6), lineWidth: 1))
    }
}

extension View {
    func panel(highlight: Color? = nil) -> some View { modifier(Panel(highlight: highlight)) }
}

func gbText(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / Double(gb)) }

/// A number that rolls to its new value.
struct RollingGB: View {
    let bytes: Int64
    var size: CGFloat = 44

    var body: some View {
        RollingText(text: gbText(bytes), unit: "GB", size: size, weight: .bold)
    }
}

/// The disk ring: fills from empty on appear, then springs to new values.
struct Ring: View {
    let value: Double
    let tint: Color
    var lineWidth: CGFloat = 18

    /// Drawn by Core Animation, so live values cost nothing.
    var body: some View {
        // The stroke used to straddle the circle's edge; the layer ring draws inside its
        // frame, so the frame grows by half a line to keep the same size, plus room for the glow.
        SmoothRing(value: value, tint: tint, lineWidth: lineWidth).padding(-lineWidth / 2)
    }
}

/// A bar that sweeps while a step has no measurable progress.
struct Shimmer: View {
    let tint: Color

    var body: some View {
        Sweep(tint: tint, cornerRadius: 3, trackColor: .white.opacity(0.08)).frame(height: 6)
    }
}

/// A progress bar with a glowing gradient fill.
struct GlowBar: View {
    let value: Double
    let tint: Color
    var height: CGFloat = 10

    /// Glides to its value with Core Animation.
    var body: some View {
        SmoothBar(value: value, colors: [tint.opacity(0.7), tint], glow: tint).frame(height: height)
    }
}

/// A short burst of falling confetti, played once.
struct Confetti: View {
    struct Piece { let x, vx, vy, spin, size: Double; let color: Color }
    @State private var start = Date()
    private let pieces: [Piece] = (0..<120).map { _ in
        Piece(x: .random(in: 0.3...0.7), vx: .random(in: -0.5...0.5), vy: .random(in: -1.3 ... -0.6),
              spin: .random(in: -8...8), size: .random(in: 5...10),
              color: [.pink, .yellow, .green, .cyan, .purple, .orange].randomElement()!)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSince(start)
                guard t < 3.5 else { return }
                for p in pieces {
                    let x = (p.x + p.vx * t * 0.5) * size.width
                    let y = size.height * 0.45 + (p.vy * t + 0.9 * t * t) * size.height * 0.5
                    var piece = ctx
                    piece.opacity = max(0, 1 - t / 3.5)
                    piece.translateBy(x: x, y: y)
                    piece.rotate(by: .radians(p.spin * t))
                    piece.fill(Path(CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2)), with: .color(p.color))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Main window

enum Tab: String, CaseIterable {
    case overview = "Overview", storage = "Clean Up", space = "Disk Space", memory = "Apps & Memory", history = "History"
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .storage: return "sparkles"
        case .space: return "chart.bar.xaxis"
        case .memory: return "memorychip.fill"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// The parts of the Clean Up page. Buttons in its summary switch between them, so none hides below the others.
enum CleanSection: CaseIterable { case clean, review, activity }

/// A label whose icon alone takes the colour.
private struct TintedIcon: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.icon.foregroundStyle(tint); configuration.title }
    }
}

/// One part of a joined switch: raised when chosen, lit under the pointer, pushed in while pressed.
private struct SwitchPartStyle: ButtonStyle {
    let on: Bool
    let motion: Namespace.ID
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .foregroundStyle(on || hovering ? .white : .white.opacity(0.7))
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background {
                if on {
                    shape.fill(Color(white: 1, opacity: 0.2))
                        .overlay(shape.strokeBorder(.white.opacity(0.22)))
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "section", in: motion)
                } else if hovering {
                    shape.fill(.white.opacity(0.09))
                }
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct MainWindow: View {
    @Environment(\.palette) private var palette
    @ObservedObject var model: Model
    @StateObject private var monitor: ProcessMonitor
    @StateObject private var space: SpaceModel
    @StateObject private var sys: SystemMonitor
    @State private var tab: Tab
    /// Whether the last switch went to a tab further right (content slides in from the right).
    @State private var forward = true
    @State private var appeared = false
    @State private var section = CleanSection.clean
    /// Whether the cards with nothing to clean are unfolded.
    @State private var showEmpty = false
    @State private var detailing: Item?
    @State private var listing: ReviewSpot?
    @State private var showSettings = false
    @State private var showBoost = false
    @Environment(\.openWindow) private var openWindow
    @AppStorage("onboarded") private var onboarded = false
    @Namespace private var tabSpace

    /// The data sources can be handed in (the website's screenshots fill them with sample data).
    init(model: Model, tab: Tab = .overview, monitor: ProcessMonitor? = nil, space: SpaceModel? = nil, sys: SystemMonitor? = nil) {
        self.model = model
        _tab = State(initialValue: tab)
        _monitor = StateObject(wrappedValue: monitor ?? ProcessMonitor())
        _space = StateObject(wrappedValue: space ?? SpaceModel())
        _sys = StateObject(wrappedValue: sys ?? SystemMonitor())
    }

    var body: some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            VStack(spacing: 0) {
                titleBar
                tabBar
                // Every tab enters the same way: a short slide from the side you're heading
                // towards, with a fade; the old one leaves the opposite way.
                ZStack {
                    tabContent
                        .id(tab)
                        .transition(.asymmetric(
                            insertion: .offset(x: forward ? 36 : -36).combined(with: .opacity),
                            removal: .offset(x: forward ? -36 : 36).combined(with: .opacity)))
                }
                .clipped()
            }
            .ignoresSafeArea(.container, edges: .top)   // the title bar row sits beside the window buttons
            .blur(radius: model.run == nil ? 0 : 6)
            .disabled(showSettings).accessibilityHidden(showSettings)   // Settings covers it

            if let run = model.run {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .transition(.opacity)
                RunPanel(model: model, run: run)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            if showSettings {
                VStack(spacing: 0) {
                    titleBar
                    SettingsPage(model: model) { closeSettings() }
                }
                .background(Backdrop())
                .ignoresSafeArea(.container, edges: .top)
                .transition(.opacity.combined(with: .offset(y: 14)))
                .zIndex(1)
            }

            if !onboarded {
                OnboardingView(model: model) { withAnimation(.spring(duration: 0.6)) { onboarded = true } }
                    .transition(.opacity.combined(with: .scale(scale: 1.03)))
                    .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 940, minHeight: 680)
        .sheet(isPresented: $model.showConfirm) { ConfirmSheet(model: model) }
        .sheet(isPresented: $showBoost) { BoostSheet(monitor: monitor) }
        .onAppear {
            // A Dock icon and a place in Cmd-Tab while the window is open, so it
            // can't get lost behind other apps (for example when Docker starts).
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.openMainWindow = { [openWindow] in openWindow(id: "main") }
            model.scanIfStale()
            withAnimation { appeared = true }
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    func closeSettings() { withAnimation(.spring(duration: 0.3, bounce: 0.15)) { showSettings = false } }

    // MARK: Tabs

    @ViewBuilder var tabContent: some View {
        switch tab {
        case .overview:
            OverviewView(sys: sys, monitor: monitor, model: model, tab: Binding(get: { tab }, set: { select($0) }))
        case .storage:
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !model.hasFullDiskAccess { FullDiskAccessCard(model: model) }
                        summary
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 12)
                        if let advice = model.advice { adviceBanner(advice) }
                        sectionSwitch
                        switch section {
                        case .clean: itemsSection
                        case .review: reviewSection
                        case .activity: activity
                        }
                    }
                    .padding(24)
                    .sheet(item: $listing) { ReviewSheet(model: model, id: $0.id) }
                    .sheet(item: $detailing) { ItemSheet(model: model, item: $0) }
                }.themedScroll()
                if section == .clean { bottomBar }
            }
            // The window can stay open for days, while Docker starts or caches grow.
            .onAppear { model.scanIfStale() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.scanIfStale()
            }
        case .space:
            SpaceView(space: space, model: model)
                .onAppear { space.log = model.log; space.changed = { model.diskChangedAt = Date() } }
        case .memory:
            AppsTab(monitor: monitor, model: model)
        case .history:
            HistoryView(recorder: .shared)
        }
    }

    /// Switches tab. The direction is set first, on its own, so the tab that leaves
    /// already knows which way to go.
    func select(_ t: Tab) {
        guard t != tab else { return }
        let all = Tab.allCases
        forward = all.firstIndex(of: t)! > all.firstIndex(of: tab)!
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.4, bounce: 0.1)) { tab = t }
        }
    }

    /// As tall as the window's own title bar, so its middle lines up with the window buttons.
    static let titleBarHeight: CGFloat = 32

    /// The logo in the middle, like a window's title, and the heart and the gear at the far end.
    var titleBar: some View {
        ZStack(alignment: .trailing) {
            AppBadge(size: 22).frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                SponsorButton()
                SettingsButton(open: Binding(get: { showSettings }, set: { on in
                    withAnimation(.spring(duration: 0.3, bounce: 0.15)) { showSettings = on }
                }))
            }
            .padding(.trailing, SettingsButton.trailing)
        }
        .frame(height: Self.titleBarHeight)
    }

    var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button {
                    select(t)
                } label: {
                    Label(t.rawValue, systemImage: t.symbol)
                        .font(.headline)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .foregroundStyle(tab == t ? .white : .secondary)
                        .background {
                            if tab == t {
                                Capsule().fill(palette.gradient)
                                    .matchedGeometryEffect(id: "tab", in: tabSpace)
                                    .shadow(color: palette.accent.opacity(0.5), radius: 8)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.white.opacity(0.06), in: Capsule())
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    // MARK: Summary

    /// The whole disk as one bar: what's used, what of that can go, and what's free.
    var summary: some View {
        let clean = model.scanning && model.sizes.isEmpty ? 0 : model.cleanable
        let used = max(model.total - model.free, 0)
        let parts: [(name: String, bytes: Int64, color: Color)] = [
            ("In use", max(used - clean - model.reviewBytes, 0), .white.opacity(0.28)),
            ("MacDoc can clean", clean, .purple),   // not the theme's colour, which can match another part
            ("You may not need", model.reviewBytes, .orange),
            ("Free", model.free, .green),
        ].filter { $0.1 > 0 }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(headline, systemImage: model.healthColor == .green ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.title2.bold()).labelStyle(TintedIcon(tint: model.healthColor))
                    Text(subline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 20)
                VStack(alignment: .trailing, spacing: 0) {
                    RollingGB(bytes: model.free, size: 30)
                    Text("free of \(formatBytes(model.total))").font(.caption).foregroundStyle(.secondary)
                }
            }
            GeometryReader { geo in
                let room = max(geo.size.width - CGFloat(parts.count - 1) * 3, 0)
                HStack(spacing: 3) {
                    ForEach(parts, id: \.name) { part in
                        let width = CGFloat(part.bytes) / CGFloat(max(model.total, 1)) * room
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(part.color)
                            // Small parts stay wide enough to see; "In use" gives up the room.
                            .frame(width: part.name == "In use" ? nil : max(width, 8))
                            .help("\(part.name): \(formatBytes(part.bytes))")
                    }
                }
            }
            .frame(height: 16)
            HStack(spacing: 22) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.name).foregroundStyle(.secondary)
                        Text(formatBytes(part.bytes)).fontWeight(.semibold).monospacedDigit()
                    }
                }
            }
            .font(.callout).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    /// Switches between the parts of the page, right above what it changes. One joined control
    /// like the window's tabs, so it reads as a switch and not as three cards.
    var sectionSwitch: some View {
        HStack(spacing: 4) {
            ForEach(CleanSection.allCases, id: \.self) { s in
                let (title, symbol, bytes): (String, String, Int64) = switch s {
                case .clean: ("Clean with MacDoc", "sparkles", model.cleanable)
                case .review: ("Check yourself", "eye.fill", model.reviewBytes)
                case .activity: ("Recent activity", "clock.arrow.circlepath", 0)
                }
                Button { withAnimation(.snappy) { section = s } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: symbol)
                        Text(title)
                        if bytes > 0 { Text(formatBytes(bytes)).fontWeight(.regular).monospacedDigit().opacity(0.8) }
                    }
                    .font(.callout.weight(.semibold)).lineLimit(1)
                }
                .buttonStyle(SwitchPartStyle(on: section == s, motion: tabSpace))
                .accessibilityAddTraits(section == s ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12)))
    }

    var headline: String {
        model.free < warnBelow ? "You're running low on space" : model.free < tightBelow ? "Space is getting tight" : "Your disk looks healthy"
    }

    var subline: String {
        model.scanning ? "Measuring what can be cleaned…"
            : model.cleanable == 0 ? "There's nothing to clean right now."
            : "MacDoc can free up to \(formatBytes(model.cleanable)). Nothing is deleted until you confirm."
    }

    func adviceBanner(_ advice: (title: String, text: String, quitApps: Bool)) -> some View {
        HStack(spacing: 12) {
            Image(systemName: advice.quitApps ? "memorychip.fill" : "arrow.triangle.2.circlepath.circle.fill")
                .font(.title).foregroundStyle(.orange)
                .symbolEffect(.rotate, options: .nonRepeating)   // once: a repeating effect costs a whole core
            VStack(alignment: .leading) {
                Text(advice.title).font(.headline)
                Text(advice.text).foregroundStyle(.secondary)
            }
            Spacer()
            if advice.quitApps {
                Button("Choose apps to quit") { showBoost = true }
                    .controlSize(.large)
            }
        }
        .panel(highlight: .orange)
        .transition(.opacity)
    }

    // MARK: Items

    var itemsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What can be cleaned").font(.title3.bold())
                if model.scanning, !model.sizes.isEmpty {
                    ProgressView().controlSize(.small).padding(.leading, 4)
                    Text("measuring").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select safe items") { withAnimation(.snappy) { model.selectSafe() } }
                Button("Select none") { withAnimation(.snappy) { model.selected = [] } }
                Button { model.refreshQuick(); model.scan() } label: { Label("Measure again", systemImage: "arrow.clockwise") }
                    .disabled(model.scanning)
            }
            .buttonStyle(.bordered)

            let bytes = { (item: Item) in model.sizes[item.id]?.bytes ?? 0 }
            let empty = model.shownItems.filter { model.sizes[$0.id] != nil && bytes($0) == 0 }
            let full = model.shownItems.filter { bytes($0) > 0 }.sorted { bytes($0) > bytes($1) }
            let safe = full.filter { $0.safety != .manual }, check = full.filter { $0.safety == .manual }
            if model.sizes.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Measuring what can be cleaned…").foregroundStyle(.secondary)
                    Shimmer(tint: palette.accent)
                }
                .panel()
            }
            HStack(alignment: .top, spacing: 14) {
                if !safe.isEmpty {
                    itemList("Safe to clean", "Rebuilt or downloaded again when needed", "checkmark.shield.fill", .green, safe)
                }
                if !check.isEmpty {
                    itemList("Check first", "Only cleaned when you tick them", "exclamationmark.triangle.fill", .orange, check)
                }
            }
            .fixedSize(horizontal: false, vertical: true)   // both as tall as the longer one
            if !empty.isEmpty {
                HStack(spacing: 8) {
                    Text("Nothing to clean in \(empty.count) more").font(.callout)
                    let names = empty.map(\.title).joined(separator: ", ")
                    Text(names).font(.caption).lineLimit(1).help(names)
                    Spacer(minLength: 0)
                    Button(showEmpty ? "Hide" : "Show") { withAnimation(.snappy) { showEmpty.toggle() } }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                if showEmpty {
                    VStack(spacing: 2) { ForEach(empty) { item in ItemRow(model: model, item: item) { detailing = item } } }
                        .rowsStayInside().panel()
                }
            }
        }
    }

    func itemList(_ title: String, _ detail: String, _ symbol: String, _ tint: Color, _ list: [Item]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Text(formatBytes(list.reduce(0) { $0 + (model.sizes[$1.id]?.bytes ?? 0) })).font(.callout.bold()).monospacedDigit().foregroundStyle(.secondary)
            }
            VStack(spacing: 2) { ForEach(list) { item in ItemRow(model: model, item: item) { detailing = item } } }
                .rowsStayInside()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }

    // MARK: Downloads and activity

    var reviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MacDoc never deletes these for you: they can hold things you want to keep.").foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(model.review) { spot in
                    if spot.id != model.review.first?.id { Divider().opacity(0.5) }
                    ReviewSpotRow(model: model, spot: spot) { listing = spot }
                }
            }
            .panel()
        }
    }

    var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Recent activity", systemImage: "list.bullet.rectangle.fill").font(.headline).foregroundStyle(palette.accent)
                Spacer()
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }.buttonStyle(.bordered)
            }
            if model.recent.isEmpty {
                Text("Nothing cleaned yet.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.recent, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .transition(.listRow)
                }
            }
            .rowsStayInside()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    // MARK: Bottom bar

    var bottomBar: some View {
        HStack(spacing: 16) {
            if model.selectedBytes > 0 {
                Text("About \(formatBytes(model.free + model.selectedBytes)) free after cleaning").foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(model.selectedItems.count) selected").font(.caption).foregroundStyle(.secondary)
                RollingGB(bytes: model.selectedBytes, size: 22)
            }
            Button {
                model.showConfirm = true
            } label: {
                Label("Review & clean", systemImage: "sparkles")
            }
            .buttonStyle(PrimaryButtonStyle(large: true))
            .disabled(model.selectedItems.isEmpty || model.isCleaning)
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
        .background(.ultraThinMaterial)
    }
}

// MARK: - Item row

/// One thing to clean: ticked by clicking anywhere on it, with what gets deleted a click away.
struct ItemRow: View {
    @ObservedObject var model: Model
    let item: Item
    let onDetails: () -> Void
    @State private var hovering = false

    var body: some View {
        let measured = model.sizes[item.id]
        let bytes = measured?.bytes ?? 0
        let isSelected = model.selected.contains(item.id) && bytes > 0
        let note = (item.safety == .slower ? "Next build is slower · " : "") + (measured?.note ?? item.removes)

        HStack(spacing: 10) {
            Button { withAnimation(.snappy) { model.toggle(item.id) } } label: {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? item.tint : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .opacity(bytes > 0 ? 1 : 0.3)
                    Image(systemName: item.symbol)
                        .font(.callout).foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(item.tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.body.weight(.semibold))
                        Text(note).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 6)
                    if measured == nil {
                        ProgressView().controlSize(.small)
                    } else if bytes > 0 {
                        Text(formatBytes(bytes)).font(.system(.body, design: .rounded).bold()).monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(bytes == 0)
            .help(note)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button("Details", action: onDetails).buttonStyle(.bordered).controlSize(.small)
                .help("See what gets deleted").accessibilityLabel("What gets deleted: \(item.title)")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.white.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .transition(.listRow)
    }
}

// MARK: - Popups

/// The whole of a list, in a popup, so the cards behind it keep their size.
struct ListSheet<Header: View, Rows: View>: View {
    let title: String, symbol: String, tint: Color, bytes: Int64?
    @ViewBuilder let header: Header
    @ViewBuilder let rows: Rows
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title2).foregroundStyle(tint).frame(width: 40, height: 40)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(title).font(.title3.bold())
                Spacer()
                if let bytes { Text(formatBytes(bytes)).font(.system(.title3, design: .rounded).bold()).monospacedDigit() }
            }
            header
            ScrollView { LazyVStack(alignment: .leading, spacing: 2) { rows }.rowsStayInside() }.themedScroll()
                .frame(maxHeight: 440).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 660)
        .background(Backdrop())
    }
}

/// How many are listed, and a button to remove them all.
struct ListCount: View {
    let text: String, button: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Text(text).font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive, action: action) { Label(button, systemImage: "trash").font(.callout) }
                .controlSize(.small).disabled(disabled)
        }
    }
}

struct ReviewListHeader: View {
    @ObservedObject var model: Model
    let spot: ReviewSpot

    var body: some View {
        let apps = spot.files.contains { $0.app != nil }, n = spot.files.count, mine = spot.deletable.count
        if mine > 0 {
            ListCount(text: "\(spot.id == "downloads" ? "Biggest " : "")\(n) \(apps ? "app" : spot.id == "downloads" ? "item" : "file")\(n == 1 ? "" : "s")"
                        + (mine < n ? "; Delete all takes \(mine) file\(mine == 1 ? "" : "s")" : ""),
                      button: apps ? "Uninstall all…" : "Delete all…", disabled: !model.removing.isEmpty) { model.confirmTrashAll(spot) }
        }
    }
}

/// What cleaning an item deletes, what happens afterwards, and its folders one by one.
struct ItemSheet: View {
    @ObservedObject var model: Model
    let item: Item
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let measured = model.sizes[item.id] ?? Measurement()
        ListSheet(title: item.title, symbol: item.symbol, tint: item.tint, bytes: measured.bytes) {
            detail("trash.fill", "Deletes", item.removes, .red)
            detail("arrow.uturn.forward.circle.fill", "Afterwards", item.after, .green)
            if measured.bytes > 0 {
                let n = measured.files.count
                ListCount(text: n > 0 ? "\(n) folder\(n == 1 ? "" : "s")" : "These can only be deleted together",
                          button: "Delete all…", disabled: model.isCleaning || !model.removing.isEmpty) {
                    if model.confirmDeleteAll(of: item) { dismiss() }   // the progress shows in the window
                }
            } else {
                Label(measured.note ?? "Nothing to clean", systemImage: "checkmark").font(.callout).foregroundStyle(.secondary)
            }
        } rows: {
            if measured.files.isEmpty {
                ForEach(measured.details, id: \.self) { line in
                    Label(line, systemImage: "doc").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6).padding(.vertical, 4)
                }
            } else {
                ForEach(measured.files) { file in
                    ReviewFileRow(file: file, busy: model.removing.contains(file.path), help: "Delete…") { model.confirmDelete(file, of: item) }
                }
            }
        }
    }

    func detail(_ symbol: String, _ title: String, _ text: String, _ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.bold())
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Everything a place to check yourself lists.
struct ReviewSheet: View {
    @ObservedObject var model: Model
    let id: String
    @State private var uninstalling: ReviewFile?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let spot = model.review.first { $0.id == id }
        ListSheet(title: spot?.title ?? "", symbol: spot?.symbol ?? "checkmark", tint: spot?.tint ?? .green, bytes: spot?.bytes) {
            if let spot {
                Text(spot.explain).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ReviewListHeader(model: model, spot: spot)
            }
        } rows: {
            ForEach(spot?.details ?? [], id: \.self) { line in
                Text(line).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(line)
            }
            ForEach(spot?.files ?? []) { file in
                ReviewFileRow(file: file, busy: model.removing.contains(file.path)) {
                    if file.app == nil { model.confirmTrash(file) } else { uninstalling = file }
                }
            }
        }
        .uninstalls($uninstalling, model: model)
        .onChange(of: spot?.files.isEmpty ?? true) { _, empty in if empty { dismiss() } }
    }
}

/// The uninstaller for a listed app. Its row goes once the uninstaller closes: taking it away
/// sooner could close the popup under it before you've read the result.
private struct UninstallSheet: ViewModifier {
    @Binding var file: ReviewFile?
    let model: Model
    @State private var removed: ReviewFile?

    func body(content: Content) -> some View {
        content.sheet(item: $file, onDismiss: { if let removed { model.dropFromReview(removed) }; removed = nil }) { file in
            if let app = file.app { RemovalSheet(removal: .app(app), model: model) { removed = file } }
        }
    }
}

extension View {
    func uninstalls(_ file: Binding<ReviewFile?>, model: Model) -> some View { modifier(UninstallSheet(file: file, model: model)) }
}

// MARK: - Review row

/// One place to check yourself. What it holds opens in a popup, so every place fits on the page.
struct ReviewSpotRow: View {
    @ObservedObject var model: Model
    let spot: ReviewSpot
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: spot.symbol).font(.title3).foregroundStyle(spot.tint)
                .frame(width: 34, height: 34)
                .background(spot.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(spot.title).font(.body.weight(.semibold))
                Text(spot.explain).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).help(spot.explain)
            }
            Spacer(minLength: 12)
            if let bytes = spot.bytes {
                Text(formatBytes(bytes)).font(.system(.body, design: .rounded).bold()).monospacedDigit()
            }
            if let path = spot.openPath {
                Button(spot.id == "trash" ? "Open Trash" : "Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            }
            if spot.id == "trash" { Button("Empty Trash…") { model.confirmEmptyTrash() } }
            if !spot.files.isEmpty || !spot.details.isEmpty {
                Button(spot.files.isEmpty ? "Details…" : "Review \(spot.files.count)…", action: onOpen)
            }
        }
        .padding(.vertical, 9)
    }
}

/// One file in a list: its icon, name and size, and a Trash button.
struct ReviewFileRow: View {
    let file: ReviewFile
    var busy = false
    var help = "Move to Trash…"
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                if let note = file.note { Text(note).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(note) }
            }
            Spacer(minLength: 6)
            Text(formatBytes(file.bytes)).font(.system(.body, design: .rounded).bold()).monospacedDigit()
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.bordered).controlSize(.small).help("Show in Finder").accessibilityLabel("Show \(file.name) in Finder")
            Button(action: onRemove) {
                Image(systemName: "trash").foregroundStyle(hovering ? .red : .secondary)
                    .opacity(busy ? 0 : 1).overlay { if busy { ProgressView().controlSize(.mini) } }
            }
            .buttonStyle(.bordered).controlSize(.small).disabled(busy).help(file.app == nil ? help : "Uninstall…")
            .accessibilityLabel("\(file.app == nil ? help : "Uninstall…") \(file.name)")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.white.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .transition(.listRow)
    }
}

// MARK: - Confirm sheet

struct ConfirmSheet: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "trash.circle.fill").font(.system(size: 40)).foregroundStyle(.pink)
                    .symbolEffect(.bounce, options: .nonRepeating)
                VStack(alignment: .leading) {
                    Text("Ready to clean \(formatBytes(model.selectedBytes))?").font(.title2.bold())
                    Text("These are caches and leftovers. Your code, documents and photos are never touched.")
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.selectedItems) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.symbol).foregroundStyle(item.tint).frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).font(.headline)
                                    Spacer()
                                    Text(formatBytes(model.sizes[item.id]?.bytes ?? 0)).font(.headline).monospacedDigit()
                                }
                                Text(item.removes).font(.callout).foregroundStyle(.secondary)
                                Text(item.after).font(.callout).foregroundStyle(item.safety == .safe ? .secondary : item.safety.color)
                                ForEach(model.sizes[item.id]?.details.prefix(6).map { $0 } ?? [], id: \.self) { line in
                                    Text("• " + line).font(.subheadline.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .padding(12)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }.themedScroll()
            .frame(maxHeight: 360)

            HStack {
                Text("Docker's figure is from its last check, so the space you get back may differ a little.")
                    .font(.callout).foregroundStyle(.secondary)
                    .opacity(model.selected.contains("docker") ? 1 : 0)
                Spacer()
                Button("Cancel") { model.showConfirm = false }
                    .keyboardShortcut(.cancelAction)
                Button {
                    model.clean(model.selectedItems, automatic: false)
                } label: {
                    Label("Clean \(model.selectedItems.count) item\(model.selectedItems.count == 1 ? "" : "s")", systemImage: "sparkles")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Backdrop())
        .preferredColorScheme(.dark)
    }
}

// MARK: - Cleaning progress

struct RunPanel: View {
    @Environment(\.palette) private var palette
    @ObservedObject var model: Model
    let run: CleanRun

    var freedSoFar: Int64 { run.freed }

    var body: some View {
        VStack(spacing: 18) {
            if run.finished {
                summary
            } else {
                VStack(spacing: 6) {
                    Text(run.automatic ? "Cleaning automatically" : "Cleaning…").font(.title2.bold())
                    Text("Step \(min(run.currentIndex + 1, run.steps.count)) of \(run.steps.count)")
                        .font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                VStack(spacing: 4) {
                    Text("Freed so far").font(.caption).foregroundStyle(.secondary)
                    RollingGB(bytes: freedSoFar)
                        .foregroundStyle(LinearGradient(colors: [.mint, .cyan], startPoint: .leading, endPoint: .trailing))
                }
                GlowBar(value: run.progress, tint: palette.accent, height: 12)
            }

            VStack(spacing: 8) {
                ForEach(run.steps) { step in StepRow(step: step) }
            }

            if run.finished {
                Button {
                    model.dismissRun()
                } label: {
                    Text("Done").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.5), radius: 30)
        .overlay { if run.finished && freedSoFar > 200_000_000 { Confetti() } }
    }

    var summary: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(LinearGradient(colors: [.mint, .green], startPoint: .top, endPoint: .bottom))
                .symbolEffect(.bounce, options: .nonRepeating)
            Text("All clean!").font(.title.bold())
            HStack(spacing: 6) {
                Text("You got back")
                RollingGB(bytes: freedSoFar, size: 28)
            }
            Text("\(formatBytes(model.free)) free now").foregroundStyle(.secondary)
        }
    }
}

struct StepRow: View {
    let step: Step

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                switch step.status {
                case .waiting:
                    Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                case .running:
                    Image(systemName: step.item.symbol).foregroundStyle(step.item.tint)
                        .symbolEffect(.pulse, options: .repeating)
                case .finished(let outcome):
                    switch outcome {
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).transition(.scale)
                    case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary).transition(.scale)
                    case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).transition(.scale)
                    }
                }
            }
            .font(.title3)
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(step.item.title).font(.subheadline.weight(.semibold))
                    Spacer()
                    if case .finished = step.status, step.freed > 0 {
                        Text("+\(formatBytes(step.freed))").font(.caption.bold()).foregroundStyle(.mint)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                switch step.status {
                case .waiting:
                    Text("Waiting").font(.caption).foregroundStyle(.secondary)
                case .running:
                    Shimmer(tint: step.item.tint)
                case .finished(let outcome):
                    Text(outcome.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(isRunning ? step.item.tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .opacity(isWaiting ? 0.55 : 1)
    }

    var isRunning: Bool { if case .running = step.status { return true }; return false }
    var isWaiting: Bool { if case .waiting = step.status { return true }; return false }
}

// MARK: - Menu bar panel

struct MenuPanel: View {
    @Environment(\.palette) private var palette
    @ObservedObject var model: Model
    @ObservedObject private var stats = SystemStats.shared
    @AppStorage(Clipboard.setting) private var clipboard = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                AppBadge(size: 22)
                Spacer()
                if clipboard {
                    Button {
                        dismiss()
                        // Once this panel has let go of the keyboard.
                        DispatchQueue.main.async { ClipboardPopup.shared.open() }
                    } label: { Label("Clipboard", systemImage: "doc.on.clipboard") }
                        .help("Open the clipboard history (⌘⇧V)")
                }
            }
            HStack(spacing: 16) {
                ZStack {
                    Ring(value: model.used, tint: model.healthColor, lineWidth: 9)
                    Text("\(Int(model.used * 100))%").font(.caption.bold())
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    RollingGB(bytes: model.free, size: 28)
                    Text("free · swap \(String(format: "%.1f", model.swapGB)) GB · up \(Int(model.uptimeDays)) days")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Divider()
            StatsBlock(stats: stats, model: model)
            if !model.vpns.isEmpty {
                Divider()
                VPNBlock(model: model)
            }
            Divider()
            BatteryBlock()
            Divider()
            CaptureBlock(model: model)
            Divider()
            KeepAwakeButton(compact: true)
            Divider()

            if let run = model.run, !run.finished {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cleaning step \(min(run.currentIndex + 1, run.steps.count)) of \(run.steps.count)…").font(.caption)
                    GlowBar(value: run.progress, tint: palette.accent, height: 8)
                }
            } else if let advice = model.advice {
                Label(advice.text, systemImage: advice.quitApps ? "memorychip" : "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.orange)
            } else {
                Text("Up to \(formatBytes(model.cleanable)) can be cleaned.").font(.caption).foregroundStyle(.secondary)
            }

            Button {
                open()
            } label: {
                Label("Open MacDoc", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle(large: true))

            Button {
                model.selectSafe()
                model.showConfirm = true
                open()
            } label: {
                Label("Review safe items to clean…", systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .disabled(model.isCleaning)

            Divider()
            HStack {
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless).font(.caption)
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { model.refreshQuick() }
    }

    func open() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The logo and the app's name.
struct AppBadge: View {
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: 8) {
            LogoMark(size: size, colored: true)
            Text("MacDoc").font(.system(size: size * 0.55, weight: .bold, design: .rounded))
        }
    }
}
