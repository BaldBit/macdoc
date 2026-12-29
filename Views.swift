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
            .blur(radius: model.run == nil ? 0 : 6)

            if let run = model.run {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .transition(.opacity)
                RunPanel(model: model, run: run)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            if showSettings {
                // A click anywhere outside the card closes it.
                Color.black.opacity(0.25).ignoresSafeArea()
                    .onTapGesture { closeSettings() }
                    .transition(.opacity)
                SettingsPopup(model: model) { closeSettings() }
                    .padding(.top, 70).padding(.trailing, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity))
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
                ScrollViewReader { page in ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !model.hasFullDiskAccess { FullDiskAccessCard(model: model) }
                        hero { withAnimation { page.scrollTo("review", anchor: .top) } }
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 12)
                        if let advice = model.advice { adviceBanner(advice) }
                        itemsSection
                        reviewSection.id("review")
                        activity
                    }
                    .padding(24)
                }.themedScroll() }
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
        .overlay(alignment: .leading) { AppBadge().padding(.leading, 24) }
        .overlay(alignment: .trailing) {
            SettingsButton(open: Binding(get: { showSettings }, set: { on in
                withAnimation(.spring(duration: 0.3, bounce: 0.15)) { showSettings = on }
            }))
            .padding(.trailing, 24)
        }
        .padding(.top, 30)   // clear of the window's traffic-light buttons
        .padding(.bottom, 4)
    }

    // MARK: Hero

    func hero(showReview: @escaping () -> Void) -> some View {
        heroTop(showReview: showReview).panel()
    }

    func heroTop(showReview: @escaping () -> Void) -> some View {
        HStack(spacing: 28) {
            ZStack {
                Ring(value: model.used, tint: model.healthColor)
                VStack(spacing: 2) {
                    RollingGB(bytes: model.free)
                    Text("free of \(formatBytes(model.total))").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 170, height: 170)
            .padding(10)

            VStack(alignment: .leading, spacing: 8) {
                Text(headline).font(.title2.bold())
                Text(subline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !model.scanning, model.reviewBytes > 0 {
                    Button("Review \(formatBytes(model.reviewBytes)) of apps and installers you may not need", action: showReview)
                        .buttonStyle(.link)
                }
            }
            Spacer(minLength: 0)
        }
    }

    var headline: String {
        model.free < warnBelow ? "You're running low on space" : model.free < tightBelow ? "Space is getting tight" : "Your disk looks healthy"
    }

    var subline: String {
        model.scanning ? "Measuring what can be cleaned…"
            : "MacDoc found \(formatBytes(model.cleanable)) of caches and leftovers. Pick what to clean below; nothing is deleted until you confirm."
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
                    .buttonStyle(PrimaryButtonStyle(colors: [.orange, .red], large: true))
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
                if model.scanning {
                    ProgressView().controlSize(.small).padding(.leading, 4)
                    Text("measuring").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select safe items") { withAnimation(.snappy) { model.selectSafe() } }
                Button("Select none") { withAnimation(.snappy) { model.selected = [] } }
                Button { model.refreshQuick(); model.scan() } label: { Label("Measure again", systemImage: "arrow.clockwise") }
                    .disabled(model.scanning)
            }
            .buttonStyle(.borderless)

            let biggest = max(model.shownItems.map { model.sizes[$0.id]?.bytes ?? 0 }.max() ?? 1, 1)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(Array(model.shownItems.enumerated()), id: \.element.id) { index, item in
                    ItemCard(model: model, item: item, fraction: Double(model.sizes[item.id]?.bytes ?? 0) / Double(biggest),
                             onDetails: { detailing = item })
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 24)
                    .animation(.spring(duration: 0.6).delay(0.15 + Double(index) * 0.05), value: appeared)
                }
            }
        }
    }

    // MARK: Downloads and activity

    @State private var uninstalling: ReviewFile?

    var reviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Review yourself").font(.title3.bold())
                Text("MacDoc never deletes these for you: they can hold things you want to keep.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(model.review) { spot in ReviewCard(model: model, spot: spot, onUninstall: { uninstalling = $0 }, onShowAll: { listing = spot }) }
            }
        }
        .uninstalls($uninstalling, model: model)
        .sheet(item: $listing) { ReviewSheet(model: model, id: $0.id) }
        .sheet(item: $detailing) { ItemSheet(model: model, item: $0) }
    }

    var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Recent activity", systemImage: "list.bullet.rectangle.fill").font(.headline).foregroundStyle(palette.accent)
                Spacer()
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }.buttonStyle(.borderless)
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

// MARK: - Item card

struct ItemCard: View {
    @ObservedObject var model: Model
    let item: Item
    let fraction: Double
    let onDetails: () -> Void
    @State private var hovering = false

    var body: some View {
        let measured = model.sizes[item.id]
        let bytes = measured?.bytes ?? 0
        let isSelected = model.selected.contains(item.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(LinearGradient(colors: [item.tint, item.tint.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: item.tint.opacity(0.5), radius: hovering ? 10 : 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.headline)
                    HStack(spacing: 6) {
                        Text(item.safety.label)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(item.safety.color.opacity(0.2), in: Capsule())
                            .foregroundStyle(item.safety.color)
                        if !item.auto {
                            Text("Manual only").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if measured == nil {
                    ProgressView().controlSize(.small)
                } else {
                    if bytes == 0 {
                        Label("Nothing to clean", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(formatBytes(bytes))
                            .font(.system(.title3, design: .rounded).bold())
                            .contentTransition(.numericText())
                    }
                }
                Button { withAnimation(.snappy) { model.toggle(item.id) } } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? item.tint : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(bytes == 0)
                .help(isSelected ? "Don't clean this" : "Clean this")
            }

            GlowBar(value: fraction, tint: item.tint, height: 5)

            HStack {
                Text(measured?.note ?? item.removes)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("What gets deleted…", action: onDetails).buttonStyle(.borderless).font(.caption)
            }
        }
        .panel(highlight: isSelected ? item.tint : nil)
        .scaleEffect(hovering ? 1.01 : 1)
        .animation(.spring(duration: 0.3), value: hovering)
        .onHover { hovering = $0 }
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
                .frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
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
            Text(text).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive, action: action) { Label(button, systemImage: "trash").font(.caption) }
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
                Label(measured.note ?? "Nothing to clean", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
            }
        } rows: {
            if measured.files.isEmpty {
                ForEach(measured.details, id: \.self) { line in
                    Label(line, systemImage: "doc").font(.caption).foregroundStyle(.secondary)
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
                Text(title).font(.caption.bold())
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Everything a review card lists.
struct ReviewSheet: View {
    @ObservedObject var model: Model
    let id: String
    @State private var uninstalling: ReviewFile?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let spot = model.review.first { $0.id == id }
        ListSheet(title: spot?.title ?? "", symbol: spot?.symbol ?? "checkmark", tint: spot?.tint ?? .green, bytes: spot?.bytes) {
            if let spot {
                Text(spot.explain).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ReviewListHeader(model: model, spot: spot)
            }
        } rows: {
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

// MARK: - Review card

struct ReviewCard: View {
    @ObservedObject var model: Model
    let spot: ReviewSpot
    let onUninstall: (ReviewFile) -> Void
    let onShowAll: () -> Void
    private let few = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: spot.symbol).font(.title3).foregroundStyle(spot.tint)
                    .frame(width: 34, height: 34)
                    .background(spot.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(spot.title).font(.headline)
                Spacer()
                if let bytes = spot.bytes {
                    Text(formatBytes(bytes)).font(.system(.headline, design: .rounded)).monospacedDigit()
                }
            }
            Text(spot.explain).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !spot.details.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(spot.details, id: \.self) { line in
                        Text("• " + line).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            if !spot.files.isEmpty {
                ReviewListHeader(model: model, spot: spot)
                VStack(spacing: 2) {
                    ForEach(spot.files.prefix(few)) { file in
                        ReviewFileRow(file: file, busy: model.removing.contains(file.path)) {
                            file.app == nil ? model.confirmTrash(file) : onUninstall(file)
                        }
                    }
                }
                .rowsStayInside()
                if spot.files.count > few {
                    Button("Show all \(spot.files.count)…", action: onShowAll).buttonStyle(.borderless).font(.caption)
                }
            }
            HStack {
                if let path = spot.openPath {
                    Button(spot.id == "trash" ? "Open Trash" : "Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                }
                if spot.id == "trash" {
                    Button("Empty Trash…") { model.confirmEmptyTrash() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }
}

/// One file in a review card: its icon, name and size, and a Trash button.
struct ReviewFileRow: View {
    let file: ReviewFile
    var busy = false
    var help = "Move to Trash…"
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.caption).lineLimit(1).truncationMode(.middle)
                if let note = file.note { Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(note) }
            }
            Spacer(minLength: 6)
            Text(formatBytes(file.bytes)).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless).help("Show in Finder")
            Button(action: onRemove) {
                Image(systemName: "trash").foregroundStyle(hovering ? .red : .secondary)
                    .opacity(busy ? 0 : 1).overlay { if busy { ProgressView().controlSize(.mini) } }
            }
            .buttonStyle(.borderless).disabled(busy).help(file.app == nil ? help : "Uninstall…")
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
                                Text(item.removes).font(.caption).foregroundStyle(.secondary)
                                Text(item.after).font(.caption).foregroundStyle(item.safety == .safe ? .secondary : item.safety.color)
                                ForEach(model.sizes[item.id]?.details.prefix(6).map { $0 } ?? [], id: \.self) { line in
                                    Text("• " + line).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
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
                    .font(.caption).foregroundStyle(.secondary)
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

/// The app's icon and name.
struct AppBadge: View {
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: size, height: size)
            Text("MacDoc").font(.system(size: size * 0.55, weight: .bold, design: .rounded))
        }
    }
}
