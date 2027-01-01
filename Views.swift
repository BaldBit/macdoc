// The MacDoc window, the menu bar panel and their animated pieces.

import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Shared pieces

func gbText(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / Double(gb)) }

/// A number that rolls to its new value.
struct RollingGB: View {
    let bytes: Int64
    var size = FigureSize.large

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
    case overview = "Overview", storage = "Clean Up", space = "Disk Space", memory = "Apps & Memory", utilities = "Utilities", history = "History"
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .storage: return "sparkles"
        case .space: return "chart.bar.xaxis"
        case .memory: return "memorychip.fill"
        case .utilities: return utilitiesSymbol
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// The parts of the Clean Up page, one tab each, so none hides below the others.
enum CleanSection { case clean, review, memory, activity }

/// A label whose icon alone takes the colour.
private struct TintedIcon: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.icon.foregroundStyle(tint); configuration.title }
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
    @State private var section: CleanSection
    /// The popup with what has nothing to clean.
    @State private var showEmpty = false
    @State private var detailing: Item?
    @State private var showSettings = false
    @Environment(\.openWindow) private var openWindow
    @AppStorage("onboarded") private var onboarded = false
    @Namespace private var tabSpace

    /// The data sources can be handed in (the website's screenshots fill them with sample data).
    init(model: Model, tab: Tab = .overview, section: CleanSection = .clean, monitor: ProcessMonitor? = nil, space: SpaceModel? = nil, sys: SystemMonitor? = nil) {
        self.model = model
        _tab = State(initialValue: tab)
        _section = State(initialValue: section)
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
        .frame(width: WindowSize.width, height: WindowSize.height)
        .background(FixedWindow())
        .sheet(isPresented: $model.showConfirm) { ConfirmSheet(model: model) }
        .onAppear {
            // A Dock icon and a place in Cmd-Tab while the window is open, so it
            // can't get lost behind other apps (for example when Docker starts).
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.openMainWindow = { [openWindow] in openWindow(id: "main") }
            model.scanIfStale()
            withAnimation { appeared = true }
            openAskedTab()
        }
        .onChange(of: model.askedTab) { openAskedTab() }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    /// A menu bar panel can open the window on its own tab.
    func openAskedTab() {
        guard let asked = model.askedTab else { return }
        model.askedTab = nil
        if showSettings { closeSettings() }
        select(asked)
    }

    func closeSettings() { withAnimation(.spring(duration: 0.3, bounce: 0.15)) { showSettings = false } }

    // MARK: Tabs

    @ViewBuilder var tabContent: some View {
        switch tab {
        case .overview:
            OverviewView(sys: sys, monitor: monitor, model: model, tab: Binding(get: { tab }, set: { select($0) }))
        case .storage:
            VStack(spacing: 0) {
                Page(scrolls: false) {
                    if !model.hasFullDiskAccess { FullDiskAccessCard(model: model) }
                    summary
                        .opacity(appeared ? 1 : 0)
                        .offset(y: appeared ? 0 : 12)
                    if let advice = model.advice { adviceBanner(advice) }
                    TabPage(selection: $section, tabs: sectionTabs) {
                        switch section {
                        case .clean: itemsSection
                        case .review: ReviewSection(model: model, warnings: warnings)
                        case .memory: FreeMemorySection(monitor: monitor, warnings: warnings)
                        case .activity: activity
                        }
                    }
                    .padding(.top, Gap.small)
                }
                .sheet(item: $detailing) { ItemSheet(model: model, item: $0) }
                .sheet(isPresented: $showEmpty) { EmptyItemsSheet(model: model) }
                bottomBar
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
        case .utilities:
            UtilitiesView(model: model) { withAnimation(.spring(duration: 0.3, bounce: 0.15)) { showSettings = true } }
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
                        .font(.strong)
                        .padding(.horizontal, 16).frame(height: 32)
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
                        .font(.pageTitle).labelStyle(TintedIcon(tint: model.healthColor))
                    Text(subline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 20)
                VStack(alignment: .trailing, spacing: 0) {
                    RollingGB(bytes: model.free)
                    Text("free of \(formatBytes(model.total))").font(.note).foregroundStyle(.secondary)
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
            .frame(height: 14)
            HStack(spacing: 24) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.name).foregroundStyle(.secondary)
                        Text(formatBytes(part.bytes)).fontWeight(.semibold).monospacedDigit()
                    }
                }
            }
            .font(.note).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    var sectionTabs: [PageTab<CleanSection>] {
        func size(_ bytes: Int64) -> String { bytes > 0 ? formatBytes(bytes) : "" }
        return [
            PageTab(value: .clean, title: "Clean with MacDoc", symbol: "sparkles", detail: size(model.cleanable)),
            PageTab(value: .review, title: "Check yourself", symbol: "eye.fill", detail: size(model.reviewBytes)),
            PageTab(value: .memory, title: "Free up memory", symbol: "memorychip.fill"),
            PageTab(value: .activity, title: "Recent activity", symbol: "clock.arrow.circlepath"),
        ]
    }

    var headline: String {
        model.free < warnBelow ? "You're running low on space" : model.free < tightBelow ? "Space is getting tight" : "Your disk looks healthy"
    }

    var subline: String {
        model.scanning ? "Measuring what can be cleaned…"
            : model.cleanable == 0 ? "There's nothing to clean right now."
            : "MacDoc can free up to \(formatBytes(model.cleanable)). Nothing is deleted until you confirm."
    }

    /// Cards above the tabs; each one leaves less room for the lists.
    var warnings: Int { (model.hasFullDiskAccess ? 0 : 1) + (model.advice == nil ? 0 : 1) }

    func adviceBanner(_ advice: (title: String, text: String, quitApps: Bool)) -> some View {
        HStack(spacing: 12) {
            Image(systemName: advice.quitApps ? "memorychip.fill" : "arrow.triangle.2.circlepath.circle.fill")
                .font(.symbolLarge).foregroundStyle(.orange)
                .symbolEffect(.rotate, options: .nonRepeating)   // once: a repeating effect costs a whole core
            VStack(alignment: .leading) {
                Text(advice.title).font(.strong)
                Text(advice.text).font(.note).foregroundStyle(.secondary)
            }
            Spacer()
            if advice.quitApps, section != .memory {
                Button("Choose apps to quit") { withAnimation(.snappy(duration: 0.25)) { section = .memory } }
            }
        }
        .panel(highlight: .orange)
        .transition(.opacity)
    }

    // MARK: Items

    var itemsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "What can be cleaned") {
                if model.scanning, !model.sizes.isEmpty {
                    ProgressView().controlSize(.small)
                    Text("Measuring…").font(.note).foregroundStyle(.secondary)
                }
                Button("Select safe items") { withAnimation(.snappy) { model.selectSafe() } }
                Button("Select none") { withAnimation(.snappy) { model.selected = [] } }
                Button { model.refreshQuick(); model.scan() } label: { Label("Measure again", systemImage: "arrow.clockwise") }
                    .disabled(model.scanning)
            }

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
            HStack(alignment: .top, spacing: Gap.cards) {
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
                    Text("Nothing to clean in \(empty.count) more").fontWeight(.semibold)
                    let names = empty.map(\.title).joined(separator: ", ")
                    Text(names).lineLimit(1).help(names)
                    Spacer(minLength: 0)
                    Button("Show") { showEmpty = true }.controlSize(.small)
                }
                .font(.note).foregroundStyle(.secondary)
                .padding(.horizontal, Gap.cards)
            }
        }
    }

    func itemList(_ title: String, _ detail: String, _ symbol: String, _ tint: Color, _ list: [Item]) -> some View {
        VStack(alignment: .leading, spacing: Gap.small) {
            HStack(spacing: Gap.small) {
                Image(systemName: symbol).font(.symbol).foregroundStyle(tint).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.heading)
                    Text(detail).font(.note).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: Gap.small)
                Text(formatBytes(list.reduce(0) { $0 + (model.sizes[$1.id]?.bytes ?? 0) })).font(.figureMedium)
            }
            Paged(items: list, size: [4, 3, 2][warnings]) { item in ItemRow(model: model, item: item) { detailing = item } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }

    // MARK: Activity

    var activity: some View {
        Card(title: "Recent activity", symbol: "clock.arrow.circlepath", accessory: {
            Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }.controlSize(.small)
        }) {
            if model.recent.isEmpty { Text("Nothing cleaned yet.").foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: Gap.small) {
                ForEach(model.recent, id: \.self) { line in
                    Text(line).font(.note).foregroundStyle(.secondary).lineLimit(1).help(line)
                        .transition(.listRow)
                }
            }
            .rowsStayInside()
        }
    }

    // MARK: Bottom bar

    var bottomBar: some View {
        HStack(spacing: 16) {
            if model.selectedBytes > 0 {
                Text("About \(formatBytes(model.free + model.selectedBytes)) free after cleaning").foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(model.selectedItems.count) selected").font(.note).foregroundStyle(.secondary)
                RollingGB(bytes: model.selectedBytes, size: FigureSize.medium)
            }
            Button {
                model.showConfirm = true
            } label: {
                Label("Review & clean", systemImage: "sparkles")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.selectedItems.isEmpty || model.isCleaning)
        }
        .padding(.horizontal, Gap.page).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}

// MARK: - Item row

/// One thing to clean: ticked by clicking anywhere on it, with what gets deleted a click away.
struct ItemRow: View {
    @ObservedObject var model: Model
    let item: Item
    let onDetails: () -> Void

    var body: some View {
        let measured = model.sizes[item.id]
        let bytes = measured?.bytes ?? 0
        let isSelected = model.selected.contains(item.id) && bytes > 0
        let note = (item.safety == .slower ? "Next build is slower · " : "") + (measured?.note ?? item.removes)

        HStack(spacing: 10) {
            Button { withAnimation(.snappy) { model.toggle(item.id) } } label: {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.symbolMedium)
                        .foregroundStyle(isSelected ? item.tint : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .opacity(bytes > 0 ? 1 : 0.3)
                    ItemIcon(item: item)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.strong)
                        Text(note).font(.note).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 6)
                    if measured == nil {
                        ProgressView().controlSize(.small)
                    } else if bytes > 0 {
                        Text(formatBytes(bytes)).font(.figure).monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(bytes == 0)
            .help(note)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button("Details", action: onDetails).controlSize(.small)
                .help("See what gets deleted").accessibilityLabel("What gets deleted: \(item.title)")
        }
        .rowCard()
    }
}

// MARK: - Popups

/// What MacDoc looked at and found nothing to clean in.
struct EmptyItemsSheet: View {
    @ObservedObject var model: Model

    var body: some View {
        let empty = model.shownItems.filter { model.sizes[$0.id]?.bytes == 0 }
        ListSheet(title: "Nothing to clean here", symbol: "checkmark", tint: .green, bytes: nil) {
            Text("MacDoc checks these too, and lists them when there is something to clean.").font(.note).foregroundStyle(.secondary)
        } rows: {
            ForEach(empty) { item in
                HStack(spacing: Gap.medium) {
                    ItemIcon(item: item)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.strong)
                        Text(model.sizes[item.id]?.note ?? item.removes).font(.note).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .rowCard()
            }
        }
    }
}

struct ItemIcon: View {
    let item: Item
    var body: some View {
        Image(systemName: item.symbol).font(.symbol).foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(item.tint.gradient, in: RoundedRectangle(cornerRadius: Corner.small, style: .continuous))
    }
}

/// The whole of a list, in a popup, so the cards behind it keep their size.
struct ListSheet<Header: View, Rows: View>: View {
    let title: String, symbol: String, tint: Color, bytes: Int64?
    @ViewBuilder let header: Header
    @ViewBuilder let rows: Rows
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.symbolLarge).foregroundStyle(tint).frame(width: 40, height: 40)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(title).font(.heading)
                Spacer()
                if let bytes { Text(formatBytes(bytes)).font(.figureMedium).monospacedDigit() }
            }
            header
            ScrollView { LazyVStack(alignment: .leading, spacing: 6) { rows }.rowsStayInside() }.themedScroll()
                .frame(maxHeight: 440).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .sheet(width: 660)
    }
}

/// How many are listed, and a button to remove them all.
struct ListCount: View {
    let text: String, button: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Text(text).font(.note).foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive, action: action) { Label(button, systemImage: "trash") }
                .controlSize(.small).disabled(disabled)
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
                Label(measured.note ?? "Nothing to clean", systemImage: "checkmark").font(.note).foregroundStyle(.secondary)
            }
        } rows: {
            if measured.files.isEmpty {
                ForEach(measured.details, id: \.self) { line in
                    Label(line, systemImage: "doc").font(.note).foregroundStyle(.secondary)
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
                Text(title).font(.strong)
                Text(text).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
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

// MARK: - Check yourself

/// A card for each place with files to go through, side by side, and a small one for each of the rest.
struct ReviewSection: View {
    @ObservedObject var model: Model
    /// Cards above the tabs; each one leaves less room for the lists.
    var warnings = 0
    @State private var uninstalling: ReviewFile?

    var body: some View {
        let lists = model.review.filter { !$0.files.isEmpty }, places = model.review.filter(\.files.isEmpty)
        let rows = max([4, 3, 1][warnings] - (places.count > 2 ? 1 : 0), 1)
        // Little room: one line of explanation instead of two.
        let tight = places.count > 2 || warnings > 0
        VStack(alignment: .leading, spacing: Gap.medium) {
            Text("MacDoc never deletes these for you: they can hold things you want to keep.").foregroundStyle(.secondary)
            if !lists.isEmpty {
                HStack(alignment: .top, spacing: Gap.cards) {
                    ForEach(lists) { list($0, rows: rows, cards: lists.count) }
                }
                .fixedSize(horizontal: false, vertical: true)   // all as tall as the longest
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.cards), count: places.count > 1 ? 2 : 1), spacing: Gap.small) {
                ForEach(places) { place($0, lines: tight ? 1 : 2) }
            }
        }
        .uninstalls($uninstalling, model: model)
    }

    private func list(_ spot: ReviewSpot, rows: Int, cards: Int) -> some View {
        let apps = spot.files.contains { $0.app != nil }, alone = cards == 1
        return VStack(alignment: .leading, spacing: Gap.small) {
            HStack(spacing: Gap.small) {
                Image(systemName: spot.symbol).font(.symbol).foregroundStyle(spot.tint).frame(width: 20)
                Text(spot.title).font(.heading).lineLimit(1)
                Spacer(minLength: Gap.small)
                if let bytes = spot.bytes { Text(formatBytes(bytes)).font(cards > 2 ? .figure : .figureMedium) }
            }
            Text(spot.explain).font(.note).foregroundStyle(.secondary).lineLimit(warnings > 0 ? 1 : 2, reservesSpace: !alone).help(spot.explain)
            Paged(items: spot.files, size: alone ? rows * 2 : rows, columns: alone ? 2 : 1, buttons: AnyView(buttons(spot, apps: apps))) { file in
                ReviewFileRow(file: file, busy: model.removing.contains(file.path), narrow: cards > 2) {
                    if file.app == nil { model.confirmTrash(file) } else { uninstalling = file }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }

    @ViewBuilder private func buttons(_ spot: ReviewSpot, apps: Bool) -> some View {
        if let path = spot.openPath { Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.accessibilityLabel("Open \(spot.title)") }
        if !spot.deletable.isEmpty {
            Button(apps ? "Uninstall all…" : "Delete all…", role: .destructive) { model.confirmTrashAll(spot) }
                .disabled(!model.removing.isEmpty)
        }
    }

    private func place(_ spot: ReviewSpot, lines: Int) -> some View {
        HStack(spacing: Gap.medium) {
            Image(systemName: spot.symbol).font(.symbolMedium).foregroundStyle(spot.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(spot.title).font(.strong).lineLimit(1)
                Text(spot.explain).font(.note).foregroundStyle(.secondary).lineLimit(lines).help(spot.explain)
            }
            Spacer(minLength: 0)
            if let bytes = spot.bytes { Text(formatBytes(bytes)).font(.figure) }
            Group {
                if let path = spot.openPath { Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.accessibilityLabel("Open \(spot.title)") }
                if spot.id == "trash" { Button("Empty…") { model.confirmEmptyTrash() }.accessibilityLabel("Empty Trash") }
            }
            .controlSize(.small)
        }
        .frame(maxHeight: .infinity)
        .rowCard()
    }
}

/// One file in a list: its icon, name and size, and a Trash button.
struct ReviewFileRow: View {
    let file: ReviewFile
    var busy = false
    var help = "Move to Trash…"
    /// In a narrow card: the size goes under the name, to leave the name its room.
    var narrow = false
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.strong).lineLimit(1).truncationMode(.middle)
                if let note = narrow ? [formatBytes(file.bytes), file.note].compactMap({ $0 }).joined(separator: " · ") : file.note { Text(note).font(.note).foregroundStyle(.secondary).lineLimit(1).help(note) }
            }
            Spacer(minLength: 6)
            if !narrow { Text(formatBytes(file.bytes)).font(.figure).monospacedDigit() }
            FinderButton(path: file.path)
            Button(action: onRemove) {
                Image(systemName: "trash").opacity(busy ? 0 : 1).overlay { if busy { ProgressView().controlSize(.mini) } }
            }
            .controlSize(.small).disabled(busy).help(file.app == nil ? help : "Uninstall…")
            .accessibilityLabel("\(file.app == nil ? help : "Uninstall…") \(file.name)")
        }
        .rowCard()
        .transition(.listRow)
    }
}

// MARK: - Confirm sheet

struct ConfirmSheet: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "trash.circle.fill").font(.symbolHero).foregroundStyle(.pink)
                    .symbolEffect(.bounce, options: .nonRepeating)
                VStack(alignment: .leading) {
                    Text("Ready to clean \(formatBytes(model.selectedBytes))?").font(.pageTitle)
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
                                    Text(item.title).font(.strong)
                                    Spacer()
                                    Text(formatBytes(model.sizes[item.id]?.bytes ?? 0)).font(.strong).monospacedDigit()
                                }
                                Text(item.removes).font(.note).foregroundStyle(.secondary)
                                Text(item.after).font(.note).foregroundStyle(item.safety == .safe ? .secondary : item.safety.color)
                                ForEach(model.sizes[item.id]?.details.prefix(3).map { $0 } ?? [], id: \.self) { line in
                                    Text("• " + line).font(.note.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                let more = (model.sizes[item.id]?.details.count ?? 0) - 3
                                if more > 0 { Text("and \(more) more, listed under Details").font(.note).foregroundStyle(.secondary) }
                            }
                        }
                        .rowCard()
                    }
                }
            }.themedScroll()
            .frame(maxHeight: 480).fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Docker's figure is from its last check, so the space you get back may differ a little.")
                    .font(.note).foregroundStyle(.secondary)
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
        .sheet(width: 620)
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
                    Text(run.automatic ? "Cleaning automatically" : "Cleaning…").font(.pageTitle)
                    Text("Step \(min(run.currentIndex + 1, run.steps.count)) of \(run.steps.count)")
                        .font(.note).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                VStack(spacing: 4) {
                    Text("Freed so far").font(.note).foregroundStyle(.secondary)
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
                .buttonStyle(PrimaryButtonStyle())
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
                .font(.symbolHero)
                .foregroundStyle(LinearGradient(colors: [.mint, .green], startPoint: .top, endPoint: .bottom))
                .symbolEffect(.bounce, options: .nonRepeating)
            Text("All clean!").font(.pageTitle)
            HStack(spacing: 6) {
                Text("You got back")
                RollingGB(bytes: freedSoFar)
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
            .font(.symbolMedium)
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(step.item.title).font(.strong)
                    Spacer()
                    if case .finished = step.status, step.freed > 0 {
                        Text("+\(formatBytes(step.freed))").font(.noteStrong).foregroundStyle(.mint)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                switch step.status {
                case .waiting:
                    Text("Waiting").font(.note).foregroundStyle(.secondary)
                case .running:
                    Shimmer(tint: step.item.tint)
                case .finished(let outcome):
                    Text(outcome.text).font(.note).foregroundStyle(.secondary).lineLimit(1)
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppBadge(size: 22)
            HStack(spacing: 16) {
                ZStack {
                    Ring(value: model.used, tint: model.healthColor, lineWidth: 9)
                    Text("\(Int(model.used * 100))%").font(.noteStrong)
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    RollingGB(bytes: model.free)
                    Text("free · swap \(String(format: "%.1f", model.swapGB)) GB · up \(Int(model.uptimeDays)) days")
                        .font(.note).foregroundStyle(.secondary)
                }
            }

            Divider()
            StatsBlock(stats: stats, model: model)
            Divider()

            if let run = model.run, !run.finished {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cleaning step \(min(run.currentIndex + 1, run.steps.count)) of \(run.steps.count)…").font(.note)
                    GlowBar(value: run.progress, tint: palette.accent, height: 8)
                }
            } else if let advice = model.advice {
                Label(advice.text, systemImage: advice.quitApps ? "memorychip" : "arrow.triangle.2.circlepath").font(.note).foregroundStyle(.orange)
            } else {
                Text("Up to \(formatBytes(model.cleanable)) can be cleaned.").font(.note).foregroundStyle(.secondary)
            }

            Button {
                open()
            } label: {
                Label("Open MacDoc", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())

            Button {
                model.selectSafe()
                model.showConfirm = true
                open()
            } label: {
                Label("Review safe items to clean…", systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            .disabled(model.isCleaning)

            Divider()
            HStack {
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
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
            Text("MacDoc").font(.heading)
        }
    }
}
